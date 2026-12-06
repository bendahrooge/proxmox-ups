package PVE::UPS::EventLog;

# A small per-node history of UPS events (power loss, low battery, lost
# communication, ...). pve-upsd appends to it, the API and CLI read it.
#
# The file holds one JSON object per line, oldest first, and is cut back to
# the newest $MAX_ENTRIES entries when it grows past that by a margin.

use strict;
use warnings;

use JSON::PP;

our $MAX_ENTRIES = 1000;

# extra lines allowed before the file is rewritten, so not every append
# rewrites it
my $SLACK = 100;

# event => [severity, text]
my $events = {
    onbatt => ['warning', 'Power failure, running on battery'],
    online => ['info', 'Power restored, back on mains'],
    lowbatt => ['error', 'Battery is low'],
    replbatt => ['warning', 'Battery needs replacement'],
    lowvolt => ['warning', 'Input voltage low, UPS is boosting it'],
    highvolt => ['warning', 'Input voltage high, UPS is trimming it'],
    voltok => ['info', 'Input voltage back to normal'],
    overload => ['error', 'UPS is overloaded'],
    overloadok => ['info', 'UPS no longer overloaded'],
    commlost => ['warning', 'Communication with the UPS lost'],
    commok => ['info', 'Communication with the UPS restored'],
    shutdown => ['error', 'Shutting down this node'],
    'shutdown-dryrun' => ['warning', 'This node would shut down now (dry run)'],
};

sub describe {
    my ($event) = @_;
    return @{ $events->{$event} // ['info', $event] };
}

# Builds the log record for one event.
sub record {
    my ($id, $event, $entry, $extra, $time) = @_;

    $entry //= {};
    $extra //= {};
    my ($severity, $text) = describe($event);

    my @details;
    push @details, $extra->{reason} if defined($extra->{reason});
    push @details, $entry->{error} if $event eq 'commlost' && defined($entry->{error});

    my $rec = {
        time => $time // time(),
        ups => $id,
        event => $event,
        severity => $severity,
        message => $text,
    };
    $rec->{details} = join('; ', @details) if @details;
    $rec->{status} = $entry->{status} if defined($entry->{status}) && length($entry->{status});

    my $metrics = $entry->{metrics} // {};
    for my $key (qw(charge runtime load input_voltage)) {
        $rec->{$key} = $metrics->{$key} if defined($metrics->{$key});
    }

    return $rec;
}

sub _read_lines {
    my ($path) = @_;
    open(my $fh, '<', $path) or return [];
    my @lines = <$fh>;
    close($fh);
    return \@lines;
}

sub append {
    my ($path, $rec) = @_;

    my $line = JSON::PP->new->canonical->encode($rec) . "\n";

    open(my $fh, '>>', $path) or die "cannot write $path: $!\n";
    print $fh $line;
    close($fh) or die "cannot write $path: $!\n";

    my $lines = _read_lines($path);
    if (@$lines > $MAX_ENTRIES + $SLACK) {
        my $tmp = "$path.tmp.$$";
        open(my $out, '>', $tmp) or die "cannot write $tmp: $!\n";
        print $out @$lines[-$MAX_ENTRIES .. -1];
        close($out) or die "cannot write $tmp: $!\n";
        chmod(0644, $tmp);
        rename($tmp, $path) or die "cannot rename $tmp to $path: $!\n";
    }

    return;
}

# Returns the logged events, newest first.
#
#   ups   - only events of this UPS
#   limit - at most this many
#   since - only events at or after this epoch time
sub list {
    my ($path, %filter) = @_;

    my $res = [];
    for my $line (reverse @{ _read_lines($path) }) {
        my $rec = eval { decode_json($line) };
        next if ref($rec) ne 'HASH';    # skip a line cut short by a crash
        next if defined($filter{ups}) && ($rec->{ups} // '') ne $filter{ups};
        last if defined($filter{since}) && ($rec->{time} // 0) < $filter{since};
        push @$res, $rec;
        last if $filter{limit} && @$res >= $filter{limit};
    }

    return $res;
}

1;
