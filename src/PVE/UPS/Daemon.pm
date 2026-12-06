package PVE::UPS::Daemon;

# Polls every configured UPS through NUT, records history, publishes the
# current state as a JSON file for the API and CLI, sends notifications and
# shuts this node down when the shutdown policy says so.

use strict;
use warnings;

use JSON::PP;

use PVE::UPS::Cluster;
use PVE::UPS::Config;
use PVE::UPS::EventLog;
use PVE::UPS::NUTClient;
use PVE::UPS::Notify;
use PVE::UPS::RRD;
use PVE::UPS::Shutdown;
use PVE::UPS::Status;

# a shutdown condition must hold for this many polls in a row before we act
my $SHUTDOWN_CONFIRM_POLLS = 2;

sub new {
    my ($class, %param) = @_;

    my $self = bless {
        config_path => $param{config_path} // '/etc/pve/ups.cfg',
        config_marker => exists $param{config_marker} ? $param{config_marker} : '/etc/pve/.version',
        cache_path => $param{cache_path} // '/var/lib/pve-ups/ups.cfg.cache',
        state_path => $param{state_path} // '/run/pve-ups/status.json',
        rrd_dir => $param{rrd_dir} // '/var/lib/pve-ups/rrd',
        # undef turns the event log off
        event_log => exists $param{event_log} ? $param{event_log} : '/var/lib/pve-ups/events.log',
        members_path => $param{members_path} // '/etc/pve/.members',
        interval => $param{interval} // 15,
        timeout => $param{timeout} // 5,
        rrd => $param{rrd} // 1,
        nodename => $param{nodename},
        on_event => $param{on_event},
        # replaceable for tests
        notifier => $param{notifier} // \&PVE::UPS::Notify::send,
        shutdown_cmd => $param{shutdown_cmd} // \&_poweroff,
        cfg => PVE::UPS::Config::parse(''),
        prev => {},
        onbatt_since => {},
        shutdown_polls => {},
        shutdown_done => {},
        stop => 0,
    }, $class;

    return $self;
}

# Powers the node off the same way the Proxmox "Shutdown" button does;
# systemd stops the guests first (pve-guests.service).
sub _poweroff {
    system('/sbin/poweroff') == 0 or die "running /sbin/poweroff failed\n";
    return;
}

sub log_msg {
    my ($self, $msg) = @_;
    # stderr ends up in the journal when run by systemd
    print STDERR "$msg\n";
}

sub nodename {
    my ($self) = @_;

    return $self->{nodename} if defined($self->{nodename});

    my $name = PVE::UPS::Cluster::nodename($self->{members});
    if (!defined($name)) {
        require Sys::Hostname;
        ($name) = split(/\./, Sys::Hostname::hostname());
    }

    return $name;
}

sub load_config {
    my ($self) = @_;

    my ($cfg, $source) = eval {
        PVE::UPS::Config::load(
            path => $self->{config_path},
            cache => $self->{cache_path},
            marker => $self->{config_marker},
        );
    };
    if (my $err = $@) {
        chomp $err;
        # keep using the last good config
        $self->log_msg("config error, keeping previous config: $err")
            if ($self->{last_config_error} // '') ne $err;
        $self->{last_config_error} = $err;
        return;
    }
    delete $self->{last_config_error};

    if (($self->{config_source} // '') ne $source) {
        $self->log_msg("using config from: $source");
        $self->{config_source} = $source;
    }
    $self->{cfg} = $cfg;

    return;
}

sub _notify_wanted {
    my ($self, $type) = @_;

    my $settings = $self->{cfg}->{settings};
    return 0 if !$settings->{notify};

    # some events share one switch
    my $name = {
        'shutdown-dryrun' => 'shutdown',
        lowvolt => 'voltage',
        highvolt => 'voltage',
        voltok => 'voltage',
        overloadok => 'overload',
    }->{$type} // $type;
    return scalar(grep { $_ eq $name } split(/,/, $settings->{'notify-events'})) ? 1 : 0;
}

sub notify {
    my ($self, $id, $type, $entry, $extra) = @_;

    eval { $self->{notifier}->($type, $id, $entry, $extra) };
    if (my $err = $@) {
        chomp $err;
        $self->log_msg("UPS '$id': sending the '$type' notification failed: $err");
    }

    return;
}

sub event {
    my ($self, $id, $type, $entry, $extra) = @_;

    my $text = {
        onbatt => 'running on battery',
        online => 'back on mains power',
        lowbatt => 'battery is low',
        replbatt => 'battery needs replacement',
        lowvolt => 'input voltage low, boosting: ' . ($entry->{metrics}->{input_voltage} // '?') . ' V',
        highvolt => 'input voltage high, trimming: ' . ($entry->{metrics}->{input_voltage} // '?') . ' V',
        voltok => 'input voltage back to normal',
        overload => 'overloaded',
        overloadok => 'no longer overloaded',
        commlost => 'communication lost: ' . ($entry->{error} // 'unknown error'),
        commok => 'communication restored',
        shutdown => 'shutting down this node: ' . ($extra->{reason} // ''),
        'shutdown-dryrun' => 'DRY RUN, this node would shut down now: ' . ($extra->{reason} // ''),
    }->{$type} // $type;

    $self->log_msg("UPS '$id': $text");
    $self->{on_event}->($id, $type, $entry) if $self->{on_event};
    $self->_log_event($id, $type, $entry, $extra);

    return if !$self->_notify_wanted($type);

    # every node sees the same UPS, so only one of them reports its state.
    # A shutdown is about this node, so each affected node reports its own.
    my $own = $type =~ /^shutdown/;
    return if !$own && !PVE::UPS::Cluster::is_reporter($entry->{host}, $self->{members});

    $self->notify($id, $type, $entry, $extra);

    return;
}

sub _log_event {
    my ($self, $id, $type, $entry, $extra) = @_;

    my $path = $self->{event_log} or return;
    eval { PVE::UPS::EventLog::append($path, PVE::UPS::EventLog::record($id, $type, $entry, $extra)) };
    if (my $err = $@) {
        chomp $err;
        $self->log_msg("writing the event log failed: $err")
            if ($self->{last_eventlog_error} // '') ne $err;
        $self->{last_eventlog_error} = $err;
    } else {
        delete $self->{last_eventlog_error};
    }

    return;
}

sub _detect_events {
    my ($self, $id, $entry) = @_;

    my $prev = $self->{prev}->{$id};
    $self->{prev}->{$id} = $entry;

    if (!$prev) {
        # first poll: report only abnormal states
        $self->event($id, 'commlost', $entry) if !$entry->{ok};
        $self->event($id, 'onbatt', $entry) if $entry->{on_battery};
        $self->event($id, 'lowbatt', $entry) if $entry->{low_battery};
        $self->event($id, 'lowvolt', $entry) if $entry->{boost};
        $self->event($id, 'highvolt', $entry) if $entry->{trim};
        $self->event($id, 'overload', $entry) if $entry->{overload};
        return;
    }

    if ($prev->{ok} && !$entry->{ok}) {
        $self->event($id, 'commlost', $entry);
    } elsif (!$prev->{ok} && $entry->{ok}) {
        $self->event($id, 'commok', $entry);
    }
    return if !$entry->{ok};

    my $rose = sub { $entry->{ $_[0] } && !$prev->{ $_[0] } };
    $self->event($id, 'onbatt', $entry) if $rose->('on_battery');
    $self->event($id, 'online', $entry)
        if $prev->{on_battery} && !$entry->{on_battery};
    $self->event($id, 'lowbatt', $entry) if $rose->('low_battery');
    $self->event($id, 'replbatt', $entry) if $rose->('replace_battery');

    # data from before the last communication loss says nothing here
    return if !$prev->{ok};
    $self->event($id, 'lowvolt', $entry) if $rose->('boost');
    $self->event($id, 'highvolt', $entry) if $rose->('trim');
    $self->event($id, 'voltok', $entry)
        if ($prev->{boost} || $prev->{trim}) && !$entry->{boost} && !$entry->{trim};
    $self->event($id, 'overload', $entry) if $rose->('overload');
    $self->event($id, 'overloadok', $entry) if $prev->{overload} && !$entry->{overload};

    return;
}

# Applies the shutdown policy for one UPS and records the outcome in $entry.
sub _check_shutdown {
    my ($self, $id, $ups, $entry, $now) = @_;

    my $settings = $self->{cfg}->{settings};
    my $mode = $settings->{'shutdown-mode'};
    my $affected = PVE::UPS::Shutdown::powers_node($ups, $self->nodename());

    if ($entry->{ok}) {
        if ($entry->{on_battery}) {
            $self->{onbatt_since}->{$id} //= $now;
        } else {
            # power is back: forget everything about this outage
            delete $self->{onbatt_since}->{$id};
            delete $self->{shutdown_polls}->{$id};
            delete $self->{shutdown_done}->{$id};
        }
    }
    # while the UPS is unreachable its last known state is kept as it is

    $entry->{onbatt_since} = $self->{onbatt_since}->{$id} if $self->{onbatt_since}->{$id};
    $entry->{shutdown} = { mode => $mode, affects_node => $affected };

    return if $mode eq 'disabled' || !$affected;

    my $reason = PVE::UPS::Shutdown::check($settings, $entry, $self->{onbatt_since}->{$id}, $now);
    if (!defined($reason)) {
        delete $self->{shutdown_polls}->{$id};
        return;
    }
    $entry->{shutdown}->{reason} = $reason;

    my $polls = ++$self->{shutdown_polls}->{$id};
    return if $polls < $SHUTDOWN_CONFIRM_POLLS;

    # act once per outage
    if ($self->{shutdown_done}->{$id}) {
        $entry->{shutdown}->{triggered} = 1;
        return;
    }
    $self->{shutdown_done}->{$id} = 1;
    $entry->{shutdown}->{triggered} = 1;

    if ($mode eq 'dry-run') {
        $self->event($id, 'shutdown-dryrun', $entry, { reason => $reason });
        return;
    }

    $self->event($id, 'shutdown', $entry, { reason => $reason });
    $self->{pending_shutdown} = 1;

    return;
}

sub _query_ups {
    my ($self, $ups) = @_;

    my $client = PVE::UPS::NUTClient->new(
        host => $ups->{host},
        port => $ups->{port},
        timeout => $self->{timeout},
    );
    my $vars = $client->list_vars($ups->{upsname});
    $client->close();

    return $vars;
}

sub _write_state {
    my ($self, $state) = @_;

    my $path = $self->{state_path};
    my $tmp = "$path.tmp.$$";
    open(my $fh, '>', $tmp) or die "cannot write $tmp: $!\n";
    print $fh JSON::PP->new->canonical->encode($state);
    close($fh) or die "cannot write $tmp: $!\n";
    chmod(0644, $tmp);
    rename($tmp, $path) or die "cannot rename $tmp to $path: $!\n";

    return;
}

sub poll_once {
    my ($self) = @_;

    $self->load_config();

    # keep the last known membership while the cluster filesystem is away
    my $members = PVE::UPS::Cluster::read_members($self->{members_path});
    $self->{members} = $members if $members;

    my $now = time();
    my $state = { updated => $now, ups => {} };
    my $ups_cfg = $self->{cfg}->{ups};

    for my $id (sort keys %$ups_cfg) {
        my $ups = $ups_cfg->{$id};
        next if $ups->{disable};

        my $entry = {
            host => $ups->{host},
            port => $ups->{port} + 0,
            upsname => $ups->{upsname},
        };
        $entry->{comment} = $ups->{comment} if defined($ups->{comment});
        $entry->{nodes} = $ups->{nodes} if defined($ups->{nodes});

        my $vars = eval { $self->_query_ups($ups) };
        if (my $err = $@) {
            chomp $err;
            my $prev = $self->{prev}->{$id};
            $entry->{ok} = 0;
            $entry->{error} = $err;
            $entry->{last_ok} = $prev->{last_ok} if $prev && $prev->{last_ok};
        } else {
            %$entry = (%$entry, %{ PVE::UPS::Status::normalize($vars) });
            $entry->{ok} = 1;
            $entry->{last_ok} = $now;
            $entry->{vars} = $vars;

            if ($self->{rrd}) {
                eval { PVE::UPS::RRD::update("$self->{rrd_dir}/$id.rrd", $entry->{metrics}) };
                if (my $err = $@) {
                    chomp $err;
                    $self->log_msg("UPS '$id': $err")
                        if ($self->{last_rrd_error}->{$id} // '') ne $err;
                    $self->{last_rrd_error}->{$id} = $err;
                } else {
                    delete $self->{last_rrd_error}->{$id};
                }
            }
        }

        $self->_detect_events($id, $entry);
        $self->_check_shutdown($id, $ups, $entry, $now);
        $state->{ups}->{$id} = $entry;
    }

    # forget UPS entries that were removed from the config
    for my $key (qw(prev onbatt_since shutdown_polls shutdown_done)) {
        for my $id (keys %{ $self->{$key} }) {
            delete $self->{$key}->{$id} if !$state->{ups}->{$id};
        }
    }

    eval { $self->_write_state($state) };
    $self->log_msg("writing state failed: $@") if $@;

    # last, so the state file and notifications are out before the node goes down
    if (delete $self->{pending_shutdown}) {
        eval { $self->{shutdown_cmd}->() };
        if (my $err = $@) {
            chomp $err;
            $self->log_msg("starting the node shutdown failed: $err");
        }
    }

    return $state;
}

sub run {
    my ($self) = @_;

    local $SIG{TERM} = sub { $self->{stop} = 1 };
    local $SIG{INT} = sub { $self->{stop} = 1 };
    local $SIG{HUP} = sub { };    # just interrupts the sleep, config is re-read every poll
    local $SIG{PIPE} = 'IGNORE';

    $self->log_msg("pve-upsd started, polling every $self->{interval}s");

    while (!$self->{stop}) {
        my $started = time();
        eval { $self->poll_once() };
        $self->log_msg("poll failed: $@") if $@;

        my $wait = $self->{interval} - (time() - $started);
        while ($wait > 0 && !$self->{stop}) {
            # sleep in short slices so signals are handled promptly
            my $slept = sleep($wait > 1 ? 1 : $wait);
            $wait -= $slept || 1;
        }
    }

    unlink($self->{state_path});
    $self->log_msg("pve-upsd stopped");

    return;
}

1;
