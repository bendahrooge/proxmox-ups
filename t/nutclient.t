use strict;
use warnings;

use Test::More;

use MockUpsd;
use PVE::UPS::NUTClient;

my $vars = {
    'battery.charge' => '100',
    'battery.runtime' => '1620',
    'device.model' => 'Back-UPS RS 1500G "rev\\2"',
    'ups.status' => 'OL CHRG',
};
my $mock = MockUpsd->start({ apc => { desc => 'APC "test" unit', vars => $vars } });

my $client = PVE::UPS::NUTClient->new(port => $mock->port(), timeout => 2);

is_deeply($client->list_ups(), { apc => 'APC "test" unit' }, 'list_ups');
is_deeply($client->list_vars('apc'), $vars, 'list_vars, including escaped values');

eval { $client->list_vars('nope') };
like($@, qr/upsd error: UNKNOWN-UPS/, 'unknown UPS reports the upsd error');

is_deeply($client->list_vars('apc'), $vars, 'client reconnects after an error');

eval { $client->list_vars("apc\nLIST UPS") };
like($@, qr/invalid UPS name/, 'rejects names that would inject protocol commands');

$client->close();
$mock->stop();

my $dead = PVE::UPS::NUTClient->new(port => $mock->port(), timeout => 1);
eval { $dead->list_ups() };
like($@, qr/cannot connect to upsd/, 'connection failure is reported');

done_testing();
