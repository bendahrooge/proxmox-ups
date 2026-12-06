package PVE::UPS::Status;

# Turns raw NUT variables into a normalized status record.

use strict;
use warnings;

# Metrics stored in the RRD, in this order: name => NUT variable.
our @METRICS = (
    [charge => 'battery.charge'],          # percent
    [runtime => 'battery.runtime'],        # seconds
    [load => 'ups.load'],                  # percent
    [input_voltage => 'input.voltage'],    # volts
    [battery_voltage => 'battery.voltage'],# volts
    [power => 'ups.realpower'],            # watts
    [on_battery => undef],                 # 0/1, derived from ups.status
);

sub metric_names {
    return map { $_->[0] } @METRICS;
}

sub _num {
    my ($value) = @_;
    return undef if !defined($value);
    return undef if $value !~ /^\s*(-?\d+(?:\.\d+)?)\s*$/;
    return $1 + 0;
}

# NUT ups.status flags we expose as booleans.
my $flag_map = {
    OL => 'online',
    OB => 'on_battery',
    LB => 'low_battery',
    RB => 'replace_battery',
    CHRG => 'charging',
    DISCHRG => 'discharging',
    FSD => 'forced_shutdown',
    OVER => 'overload',
    BYPASS => 'bypass',
    BOOST => 'boost',    # input voltage low, the UPS raises it
    TRIM => 'trim',      # input voltage high, the UPS lowers it
};

sub normalize {
    my ($vars) = @_;

    my $raw = $vars->{'ups.status'} // '';
    my @flags = grep { length } split(/\s+/, $raw);
    my %have = map { $_ => 1 } @flags;

    my $res = {
        status => $raw,
        flags => \@flags,
    };
    $res->{ $flag_map->{$_} } = $have{$_} ? 1 : 0 for keys %$flag_map;

    my $metrics = {};
    for my $def (@METRICS) {
        my ($name, $var) = @$def;
        next if !defined($var);
        $metrics->{$name} = _num($vars->{$var});
    }
    $metrics->{on_battery} = $res->{on_battery} if @flags;

    # many consumer units (e.g. APC Back-UPS) report load percent and nominal
    # power, but no measured power
    if (!defined($metrics->{power})) {
        my $nominal = _num($vars->{'ups.realpower.nominal'});
        if (defined($nominal) && defined($metrics->{load})) {
            $metrics->{power} = sprintf('%.1f', $nominal * $metrics->{load} / 100) + 0;
        }
    }
    $res->{metrics} = $metrics;

    $res->{info} = {
        manufacturer => $vars->{'device.mfr'} // $vars->{'ups.mfr'},
        model => $vars->{'device.model'} // $vars->{'ups.model'},
        serial => $vars->{'device.serial'} // $vars->{'ups.serial'},
        driver => $vars->{'driver.name'},
    };
    for my $value (values %{ $res->{info} }) {
        # some devices pad these strings, e.g. the serial of APC Back-UPS units
        $value =~ s/^\s+|\s+$//g if defined($value);
    }

    return $res;
}

1;
