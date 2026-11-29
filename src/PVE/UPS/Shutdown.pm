package PVE::UPS::Shutdown;

# Decides when a node has to shut down because of its UPS. Pure functions
# only; the daemon acts on the result.

use strict;
use warnings;

# Does the UPS power this node according to its 'nodes' list?
sub powers_node {
    my ($ups, $nodename) = @_;

    return 0 if !defined($nodename) || !defined($ups->{nodes});
    return scalar(grep { $_ eq $nodename } split(/,/, $ups->{nodes})) ? 1 : 0;
}

# Returns a human readable reason if a shutdown condition is met, else undef.
#
#   $settings     - global settings from the config
#   $entry        - current status record of the UPS
#   $onbatt_since - epoch when the UPS was first seen on battery (or undef)
#   $now          - current epoch
#
# Conditions only apply while the UPS is reachable and on battery. A UPS we
# cannot talk to never triggers a shutdown.
sub check {
    my ($settings, $entry, $onbatt_since, $now) = @_;

    return undef if !$entry->{ok} || !$entry->{on_battery};

    my $metrics = $entry->{metrics} // {};

    if ($settings->{'shutdown-lowbatt'} && $entry->{low_battery}) {
        return 'the UPS reports a low battery';
    }

    my $min_runtime = $settings->{'shutdown-runtime'} // 0;
    if ($min_runtime > 0 && defined($metrics->{runtime})) {
        my $left = $metrics->{runtime};
        if ($left <= $min_runtime * 60) {
            return sprintf('%d min of runtime left (limit %d min)', int($left / 60), $min_runtime);
        }
    }

    my $min_charge = $settings->{'shutdown-charge'} // 0;
    if ($min_charge > 0 && defined($metrics->{charge}) && $metrics->{charge} <= $min_charge) {
        return sprintf('battery charge is %s%% (limit %d%%)', $metrics->{charge}, $min_charge);
    }

    my $timer = $settings->{'shutdown-timer'} // 0;
    if ($timer > 0 && defined($onbatt_since) && $now - $onbatt_since >= $timer * 60) {
        return sprintf(
            'on battery for %d min (limit %d min)', int(($now - $onbatt_since) / 60), $timer,
        );
    }

    return undef;
}

1;
