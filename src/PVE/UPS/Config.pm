package PVE::UPS::Config;

# Parser and writer for ups.cfg. The format follows the Proxmox section
# config style:
#
#   settings: global
#       notify 1
#       shutdown-mode dry-run
#       shutdown-runtime 5
#
#   ups: rack1
#       host 192.168.1.10
#       port 3493
#       upsname apc
#       nodes pve1,pve2
#       comment APC Back-UPS in rack 1
#
# The cluster-wide copy lives in /etc/pve/ups.cfg. Every node keeps a local
# cache, because /etc/pve becomes unavailable when the cluster loses quorum
# or pmxcfs is down, which is exactly when a UPS matters.

use strict;
use warnings;

my $id_re = qr/[A-Za-z][A-Za-z0-9_-]*/;
my $node_re = qr/[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?/;

# notification switches; 'voltage' covers lowvolt, highvolt and voltok,
# 'overload' covers overload and overloadok
our @EVENTS = qw(onbatt online lowbatt replbatt voltage overload commlost commok shutdown);
our @SHUTDOWN_MODES = qw(disabled dry-run enabled);

sub _int_range {
    my ($min, $max) = @_;
    return sub { $_[0] =~ /^\d+$/ && $_[0] >= $min && $_[0] <= $max };
}

my $ups_properties = {
    host => sub { $_[0] =~ /^[A-Za-z0-9_.:-]+$/ },
    port => _int_range(1, 65535),
    upsname => sub { $_[0] =~ /^[A-Za-z0-9_.-]+$/ },
    # the cluster nodes this UPS powers; only these shut down for it
    nodes => sub { $_[0] =~ /^$node_re(?:,$node_re)*$/ },
    comment => sub { $_[0] !~ /[\r\n]/ },
    disable => sub { $_[0] =~ /^[01]$/ },
};

my $settings_properties = {
    notify => sub { $_[0] =~ /^[01]$/ },
    'notify-events' => sub {
        my %known = map { $_ => 1 } @EVENTS;
        return !grep { !$known{$_} } split(/,/, $_[0], -1);
    },
    'shutdown-mode' => sub {
        my ($value) = @_;
        return scalar(grep { $_ eq $value } @SHUTDOWN_MODES);
    },
    'shutdown-runtime' => _int_range(0, 1440),    # minutes of runtime left, 0 = off
    'shutdown-charge' => _int_range(0, 100),      # percent, 0 = off
    'shutdown-timer' => _int_range(0, 1440),      # minutes on battery, 0 = off
    'shutdown-lowbatt' => sub { $_[0] =~ /^[01]$/ },
};

sub settings_defaults {
    return {
        notify => 1,
        'notify-events' => join(',', @EVENTS),
        'shutdown-mode' => 'disabled',
        'shutdown-runtime' => 0,
        'shutdown-charge' => 0,
        'shutdown-timer' => 0,
        'shutdown-lowbatt' => 1,
    };
}

sub settings_keys {
    return sort keys %$settings_properties;
}

# Dies with a message unless $value is valid for the property.
sub check_property {
    my ($type, $key, $value) = @_;

    my $props = $type eq 'settings' ? $settings_properties : $ups_properties;
    my $check = $props->{$key} or die "unknown property '$key'\n";
    die "invalid value for '$key'\n" if !defined($value) || !$check->($value);

    return;
}

sub parse {
    my ($text, $filename) = @_;

    $filename //= 'ups.cfg';

    my $cfg = { ups => {}, settings => {} };
    my ($current, $current_type);
    my $seen_settings = 0;
    my $lineno = 0;

    for my $line (split(/\n/, $text // '')) {
        $lineno++;
        next if $line =~ /^\s*(#.*)?$/;

        if ($line =~ /^(\S+):\s*(\S+)\s*$/) {
            my ($type, $id) = ($1, $2);
            if ($type eq 'ups') {
                die "$filename line $lineno: invalid UPS id '$id'\n" if $id !~ /^$id_re$/;
                die "$filename line $lineno: duplicate UPS id '$id'\n" if $cfg->{ups}->{$id};
                $current = $cfg->{ups}->{$id} = {};
            } elsif ($type eq 'settings') {
                die "$filename line $lineno: the settings section must be named 'global'\n"
                    if $id ne 'global';
                die "$filename line $lineno: duplicate settings section\n" if $seen_settings++;
                $current = $cfg->{settings};
            } else {
                die "$filename line $lineno: unknown section type '$type'\n";
            }
            $current_type = $type;
        } elsif ($line =~ /^\s+(\S+)\s+(.*?)\s*$/) {
            my ($key, $value) = ($1, $2);
            die "$filename line $lineno: property outside of a section\n" if !$current;
            eval { check_property($current_type, $key, $value) };
            die "$filename line $lineno: $@" if $@;
            die "$filename line $lineno: duplicate property '$key'\n" if exists $current->{$key};
            $current->{$key} = $value;
        } else {
            die "$filename line $lineno: syntax error\n";
        }
    }

    for my $id (keys %{ $cfg->{ups} }) {
        my $ups = $cfg->{ups}->{$id};
        $ups->{host} //= '127.0.0.1';
        $ups->{port} //= 3493;
        $ups->{upsname} //= $id;
    }

    my $defaults = settings_defaults();
    $cfg->{settings}->{$_} //= $defaults->{$_} for keys %$defaults;

    return $cfg;
}

# Turns a config back into text. Comments in the original file are not kept.
sub serialize {
    my ($cfg) = @_;

    my $out = '';

    my $defaults = settings_defaults();
    my $settings = $cfg->{settings} // {};
    my @changed = grep {
        defined($settings->{$_}) && $settings->{$_} ne $defaults->{$_}
    } settings_keys();
    if (@changed) {
        $out .= "settings: global\n";
        $out .= "\t$_ $settings->{$_}\n" for @changed;
        $out .= "\n";
    }

    for my $id (sort keys %{ $cfg->{ups} // {} }) {
        my $ups = $cfg->{ups}->{$id};
        $out .= "ups: $id\n";
        for my $key (qw(host port upsname nodes comment disable)) {
            my $value = $ups->{$key};
            next if !defined($value) || $value eq '';
            next if $key eq 'disable' && !$value;
            $out .= "\t$key $value\n";
        }
        $out .= "\n";
    }

    # make sure what we write can be read back
    parse($out, 'generated config');

    return $out;
}

sub _read_file {
    my ($path) = @_;
    open(my $fh, '<', $path) or return undef;
    local $/ = undef;
    my $text = <$fh>;
    close($fh);
    return $text // '';
}

sub _write_file_atomic {
    my ($path, $text) = @_;
    my $tmp = "$path.tmp.$$";
    open(my $fh, '>', $tmp) or die "cannot write $tmp: $!\n";
    print $fh $text;
    close($fh) or die "cannot write $tmp: $!\n";
    rename($tmp, $path) or die "cannot rename $tmp to $path: $!\n";
    return;
}

# Loads the config, preferring the cluster copy and maintaining the cache.
#
#   path   - cluster-wide config file
#   cache  - local cache file (optional)
#   marker - file that exists whenever the directory holding 'path' is really
#            available (for /etc/pve: /etc/pve/.version). Without a marker a
#            missing config file is always treated as "no UPS configured".
#
# Returns ($cfg, $source) with $source being 'cluster', 'cache' or 'none'.
# Dies if the cluster copy exists but does not parse.
sub load {
    my (%param) = @_;

    my ($path, $cache, $marker) = @param{qw(path cache marker)};

    my $text = _read_file($path);
    if (defined($text)) {
        my $cfg = parse($text, $path);
        if (defined($cache)) {
            my $cached = _read_file($cache);
            if (!defined($cached) || $cached ne $text) {
                eval { _write_file_atomic($cache, $text) };
                warn "updating config cache failed: $@" if $@;
            }
        }
        return ($cfg, 'cluster');
    }

    my $available = !defined($marker) || -e $marker;
    if ($available) {
        # the config was really removed, so drop the cache as well
        unlink($cache) if defined($cache);
        return (parse(''), 'none');
    }

    if (defined($cache)) {
        my $cached = _read_file($cache);
        return (parse($cached, $cache), 'cache') if defined($cached);
    }

    return (parse(''), 'none');
}

1;
