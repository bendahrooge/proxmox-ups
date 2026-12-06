use strict;
use warnings;

use File::Temp qw(tempdir);
use JSON::PP;
use Test::More;

use MockUpsd;
use PVE::UPS::Daemon;
use PVE::UPS::EventLog;

my $dir = tempdir(CLEANUP => 1);

sub put {
    my ($file, $text) = @_;
    open(my $fh, '>', $file) or die $!;
    print $fh $text;
    close($fh);
}

sub start_mock {
    my ($status) = @_;
    return MockUpsd->start({
        apc => {
            desc => 'test',
            vars => {
                'ups.status' => $status,
                'battery.charge' => '80',
                'battery.runtime' => '900',
                'ups.load' => '25',
            },
        },
    });
}

my @events;
my $mock = start_mock('OL');

put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n"
    . "ups: off\n\tport 1\n\tdisable 1\n");

my $daemon = PVE::UPS::Daemon->new(
    config_path => "$dir/ups.cfg",
    config_marker => undef,
    cache_path => "$dir/cache",
    state_path => "$dir/status.json",
    rrd => 0,
    event_log => "$dir/events.log",
    timeout => 2,
    members_path => "$dir/none",
    notifier => sub { },
    on_event => sub { push @events, "$_[0]:$_[1]" },
);

# keep test output clean
{
    no warnings 'redefine';
    *PVE::UPS::Daemon::log_msg = sub { };
}

my $state = $daemon->poll_once();
ok($state->{ups}->{main}->{ok}, 'UPS polled');
ok(!exists $state->{ups}->{off}, 'disabled UPS skipped');
is($state->{ups}->{main}->{metrics}->{charge}, 80, 'metrics present');
is($state->{ups}->{main}->{vars}->{'ups.load'}, '25', 'raw vars present');
is_deeply(\@events, [], 'no events for a healthy first poll');

open(my $fh, '<', "$dir/status.json") or die $!;
my $on_disk = decode_json(do { local $/; <$fh> });
close($fh);
is($on_disk->{ups}->{main}->{status}, 'OL', 'state file written');

# power failure
$mock->stop();
$mock = start_mock('OB DISCHRG');
put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n");
$daemon->poll_once();
is_deeply(\@events, ['main:onbatt'], 'onbatt event');

@events = ();
$daemon->poll_once();
is_deeply(\@events, [], 'no repeated event while the state is unchanged');

# battery runs low
$mock->stop();
$mock = start_mock('OB DISCHRG LB');
put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n");
$daemon->poll_once();
is_deeply(\@events, ['main:lowbatt'], 'lowbatt event');

# upsd goes away
@events = ();
$mock->stop();
$state = $daemon->poll_once();
is_deeply(\@events, ['main:commlost'], 'commlost event');
ok(!$state->{ups}->{main}->{ok}, 'state marks the failure');
ok($state->{ups}->{main}->{last_ok}, 'last_ok is kept');

# mains and upsd return
@events = ();
$mock = start_mock('OL CHRG');
put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n");
$daemon->poll_once();
is_deeply(\@events, ['main:commok'], 'commok event');

# input voltage drops, the UPS boosts
@events = ();
$mock->stop();
$mock = start_mock('OL BOOST');
put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n");
$daemon->poll_once();
is_deeply(\@events, ['main:lowvolt'], 'lowvolt event');

@events = ();
$mock->stop();
$mock = start_mock('OL OVER');
put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n");
$daemon->poll_once();
is_deeply(\@events, ['main:voltok', 'main:overload'], 'voltok and overload events');

@events = ();
$mock->stop();
$mock = start_mock('OL');
put("$dir/ups.cfg", "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n");
$daemon->poll_once();
is_deeply(\@events, ['main:overloadok'], 'overloadok event');

is_deeply(
    [map { $_->{event} } reverse @{ PVE::UPS::EventLog::list("$dir/events.log") }],
    [qw(onbatt lowbatt commlost commok lowvolt voltok overload overloadok)],
    'events are logged in order',
);

# broken config keeps the previous one
put("$dir/ups.cfg", "garbage\n");
$state = $daemon->poll_once();
ok($state->{ups}->{main}->{ok}, 'previous config stays active when the new one is broken');

$mock->stop();

done_testing();
