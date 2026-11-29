use strict;
use warnings;

use Test::More;

use PVE::UPS::Status;

my $s = PVE::UPS::Status::normalize({
    'ups.status' => 'OB DISCHRG LB',
    'battery.charge' => '17',
    'battery.runtime' => '240',
    'ups.load' => '32',
    'input.voltage' => '0.0',
    'battery.voltage' => '24.1',
    'ups.realpower.nominal' => '865',
    'device.mfr' => 'American Power Conversion',
    'device.model' => 'Back-UPS RS 1500G',
});

is($s->{on_battery}, 1, 'on battery');
is($s->{online}, 0, 'not online');
is($s->{low_battery}, 1, 'low battery');
is($s->{replace_battery}, 0, 'no replace flag');
is_deeply($s->{flags}, [qw(OB DISCHRG LB)], 'flags');
is($s->{metrics}->{charge}, 17, 'charge');
is($s->{metrics}->{runtime}, 240, 'runtime');
is($s->{metrics}->{input_voltage}, 0, 'zero input voltage is kept');
is($s->{metrics}->{power}, 276.8, 'power derived from load and nominal power');
is($s->{metrics}->{on_battery}, 1, 'on_battery metric');
is($s->{info}->{model}, 'Back-UPS RS 1500G', 'model');

$s = PVE::UPS::Status::normalize({ 'ups.status' => 'OL', 'ups.realpower' => '120', 'ups.load' => 'n/a' });
is($s->{online}, 1, 'online');
is($s->{metrics}->{power}, 120, 'measured power wins');
is($s->{metrics}->{load}, undef, 'non-numeric value becomes undef');
is($s->{metrics}->{on_battery}, 0, 'on_battery metric is 0 when online');

$s = PVE::UPS::Status::normalize({});
is($s->{metrics}->{on_battery}, undef, 'no status means unknown on_battery metric');

done_testing();
