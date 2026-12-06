use strict;
use warnings;

use File::Temp qw(tempdir);
use Test::More;

use MockUpsd;
use PVE::UPS::Cluster;
use PVE::UPS::Config;
use PVE::UPS::Daemon;
use PVE::UPS::Notify;
use PVE::UPS::Shutdown;

# --- settings in the config ---------------------------------------------------

my $cfg = PVE::UPS::Config::parse("ups: a\n");
is_deeply($cfg->{settings}, PVE::UPS::Config::settings_defaults(), 'defaults without a settings section');
is($cfg->{settings}->{'shutdown-mode'}, 'disabled', 'shutdown is disabled by default');

$cfg = PVE::UPS::Config::parse(<<"EOF");
settings: global
\tnotify 0
\tnotify-events onbatt,lowbatt
\tshutdown-mode dry-run
\tshutdown-runtime 5

ups: a
\tnodes pve1,pve3
EOF
is($cfg->{settings}->{notify}, 0, 'notify');
is($cfg->{settings}->{'shutdown-runtime'}, 5, 'runtime limit');
is($cfg->{settings}->{'shutdown-charge'}, 0, 'unset settings keep their default');
is($cfg->{ups}->{a}->{nodes}, 'pve1,pve3', 'nodes');

my $text = PVE::UPS::Config::serialize($cfg);
is_deeply(PVE::UPS::Config::parse($text), $cfg, 'serialize and parse round trip');
unlike($text, qr/shutdown-charge/, 'default values are not written');

$cfg->{settings}->{'notify-events'} = '';
is_deeply(PVE::UPS::Config::parse(PVE::UPS::Config::serialize($cfg)), $cfg, 'empty event list round trips');

for my $bad (
    "settings: other\n",
    "settings: global\nsettings: global\n",
    "settings: global\n\tshutdown-mode now\n",
    "settings: global\n\tshutdown-charge 101\n",
    "settings: global\n\tnotify-events onbatt,bogus\n",
    "ups: a\n\tnodes pve1,,pve2\n",
    "ups: a\n\tnodes pve1;rm\n",
) {
    eval { PVE::UPS::Config::parse($bad) };
    ok($@, 'rejects: ' . ($bad =~ s/\s+/ /gr));
}

# --- shutdown conditions ------------------------------------------------------

my $s = { %{ PVE::UPS::Config::settings_defaults() } };
my $on_batt = sub {
    my (%m) = @_;
    my $low = delete $m{low};
    return { ok => 1, on_battery => 1, low_battery => $low ? 1 : 0, metrics => {%m} };
};
my $check = \&PVE::UPS::Shutdown::check;

is($check->($s, { ok => 1, on_battery => 0, low_battery => 1, metrics => { charge => 1, runtime => 1 } }, undef, 1000),
    undef, 'never while on mains');
is($check->($s, { ok => 0, on_battery => 1, low_battery => 1 }, 0, 99999), undef, 'never while unreachable');
is($check->($s, $on_batt->(charge => 90, runtime => 3000), 1000, 1010), undef, 'healthy battery: no reason');
like($check->($s, $on_batt->(low => 1), 1000, 1010), qr/low battery/, 'low battery flag');
is($check->({ %$s, 'shutdown-lowbatt' => 0 }, $on_batt->(low => 1), 1000, 1010), undef, 'low battery flag can be ignored');

my $rt = { %$s, 'shutdown-runtime' => 5 };
is($check->($rt, $on_batt->(runtime => 301), 1000, 1010), undef, 'runtime just above the limit');
like($check->($rt, $on_batt->(runtime => 300), 1000, 1010), qr/5 min of runtime left/, 'runtime at the limit');
is($check->($rt, $on_batt->(charge => 50), 1000, 1010), undef, 'unknown runtime does not trigger');

my $ch = { %$s, 'shutdown-charge' => 30 };
is($check->($ch, $on_batt->(charge => 31), 1000, 1010), undef, 'charge above the limit');
like($check->($ch, $on_batt->(charge => 30), 1000, 1010), qr/charge is 30%/, 'charge at the limit');

my $tm = { %$s, 'shutdown-timer' => 10 };
is($check->($tm, $on_batt->(charge => 99), 1000, 1599), undef, 'timer not reached');
like($check->($tm, $on_batt->(charge => 99), 1000, 1600), qr/on battery for 10 min/, 'timer reached');

ok(PVE::UPS::Shutdown::powers_node({ nodes => 'pve1,pve3' }, 'pve3'), 'node is powered');
ok(!PVE::UPS::Shutdown::powers_node({ nodes => 'pve1,pve3' }, 'pve'), 'no partial name match');
ok(!PVE::UPS::Shutdown::powers_node({}, 'pve3'), 'no nodes listed means no node');

# --- which node reports -------------------------------------------------------

my $members = sub {
    my ($self, %online) = @_;
    return {
        nodename => $self,
        nodelist => {
            pve1 => { id => 1, online => $online{pve1} // 1, ip => '10.0.0.1' },
            pve2 => { id => 2, online => $online{pve2} // 1, ip => '10.0.0.2' },
            pve3 => { id => 3, online => $online{pve3} // 1, ip => '10.0.0.3' },
        },
    };
};
my $rep = \&PVE::UPS::Cluster::is_reporter;
ok($rep->('127.0.0.1', $members->('pve2')), 'loopback UPS: every node reports');
ok($rep->('10.0.0.3', $members->('pve3')), 'the node serving the UPS reports');
ok(!$rep->('10.0.0.3', $members->('pve1')), 'other nodes stay quiet');
ok($rep->('10.9.9.9', $members->('pve1')), 'external UPS: first online node reports');
ok(!$rep->('10.9.9.9', $members->('pve2')), 'external UPS: others stay quiet');
ok($rep->('10.9.9.9', $members->('pve2', pve1 => 0)), 'external UPS: next node takes over');
ok($rep->('10.0.0.3', undef), 'no membership information: report');
is(scalar(grep { $rep->('10.9.9.9', $members->($_)) } qw(pve1 pve2 pve3)), 1, 'exactly one reporter');

# --- notification content -----------------------------------------------------

my ($severity, $data, $fields) = PVE::UPS::Notify::build(
    'shutdown', 'apc',
    { status => 'OB LB', metrics => { charge => 12, runtime => 185, load => 30 }, info => { model => 'Back-UPS' } },
    { reason => 'battery charge is 12% (limit 20%)' },
);
is($severity, 'error', 'severity');
is($data->{message}, "UPS 'apc': shutting down node. Reason: battery charge is 12% (limit 20%).", 'message');
is($data->{runtime}, '3 min', 'runtime text');
is($data->{'input-voltage'}, 'unknown', 'missing values are spelled out');
is_deeply($fields, { type => 'ups', ups => 'apc', event => 'shutdown' }, 'matcher fields');
eval { PVE::UPS::Notify::build('bogus', 'apc', {}) };
like($@, qr/unknown event/, 'unknown event rejected');

# --- daemon: notifications and shutdown ---------------------------------------

my $dir = tempdir(CLEANUP => 1);

sub put {
    my ($file, $text) = @_;
    open(my $fh, '>', $file) or die $!;
    print $fh $text;
    close($fh);
}

my (@sent, $poweroffs, $mock);

sub scenario {
    my (%p) = @_;

    $mock->stop() if $mock;
    $mock = MockUpsd->start({ apc => { desc => 't', vars => $p{vars} } });
    put("$dir/ups.cfg", ($p{settings} // '') . "ups: main\n\tport " . $mock->port() . "\n\tupsname apc\n" . ($p{ups} // ''));
    return;
}

sub new_daemon {
    my (%p) = @_;
    @sent = ();
    $poweroffs = 0;
    put("$dir/members", '{"nodename":"' . ($p{node} // 'pve3') . '","nodelist":{'
        . '"pve1":{"id":1,"online":1,"ip":"10.0.0.1"},"pve3":{"id":3,"online":1,"ip":"127.0.0.1"}}}');
    my $d = PVE::UPS::Daemon->new(
        config_path => "$dir/ups.cfg",
        config_marker => undef,
        cache_path => "$dir/cache",
        state_path => "$dir/status.json",
        members_path => "$dir/members",
        rrd => 0,
        event_log => undef,
        timeout => 2,
        notifier => sub { push @sent, $_[0]; die "mail is down\n" if $p{notify_fails}; },
        shutdown_cmd => sub { $poweroffs++ },
    );
    return $d;
}

{
    no warnings 'redefine';
    *PVE::UPS::Daemon::log_msg = sub { };
}

my $online = { 'ups.status' => 'OL', 'battery.charge' => '100', 'battery.runtime' => '1500' };
my $onbatt = { 'ups.status' => 'OB DISCHRG', 'battery.charge' => '80', 'battery.runtime' => '1200' };
my $low = { 'ups.status' => 'OB DISCHRG', 'battery.charge' => '15', 'battery.runtime' => '200' };

# notifications
scenario(vars => $online);
my $d = new_daemon();
$d->poll_once();
scenario(vars => $onbatt);
$d->poll_once();
scenario(vars => $online);
$d->poll_once();
is_deeply(\@sent, [qw(onbatt online)], 'events are notified');

scenario(vars => $online, settings => "settings: global\n\tnotify-events lowbatt\n\n");
$d = new_daemon();
$d->poll_once();
scenario(vars => $onbatt, settings => "settings: global\n\tnotify-events lowbatt\n\n");
$d->poll_once();
is_deeply(\@sent, [], 'events that are switched off are not notified');

scenario(vars => $online, settings => "settings: global\n\tnotify 0\n\n");
$d = new_daemon();
$d->poll_once();
scenario(vars => $onbatt, settings => "settings: global\n\tnotify 0\n\n");
$d->poll_once();
is_deeply(\@sent, [], 'notify 0 silences everything');

# disabled (default): nothing happens even with a nearly empty battery
my $limits = "\tshutdown-charge 20\n\n";
scenario(vars => $low, ups => "\tnodes pve3\n");
$d = new_daemon();
my $state;
$state = $d->poll_once() for 1 .. 3;
is($poweroffs, 0, 'disabled: no shutdown');
is($state->{ups}->{main}->{shutdown}->{mode}, 'disabled', 'state shows the mode');

# dry run: notifies once, never powers off
scenario(vars => $low, ups => "\tnodes pve3\n", settings => "settings: global\n\tshutdown-mode dry-run\n$limits");
$d = new_daemon();
$state = $d->poll_once();
ok(!$state->{ups}->{main}->{shutdown}->{triggered}, 'not triggered on the first poll');
like($state->{ups}->{main}->{shutdown}->{reason}, qr/charge is 15%/, 'reason is shown right away');
$state = $d->poll_once() for 1 .. 3;
is($poweroffs, 0, 'dry run: no shutdown');
is(scalar(grep { $_ eq 'shutdown-dryrun' } @sent), 1, 'dry run: one notification');
ok($state->{ups}->{main}->{shutdown}->{triggered}, 'state shows it triggered');

# enabled: powers off exactly once, after two polls
my $enabled = "settings: global\n\tshutdown-mode enabled\n$limits";
scenario(vars => $low, ups => "\tnodes pve3\n", settings => $enabled);
$d = new_daemon();
$d->poll_once();
is($poweroffs, 0, 'enabled: not on the first poll');
$d->poll_once();
is($poweroffs, 1, 'enabled: shutdown on the second poll');
$d->poll_once() for 1 .. 3;
is($poweroffs, 1, 'enabled: only once per outage');
is(scalar(grep { $_ eq 'shutdown' } @sent), 1, 'one shutdown notification');

# a failing notification must not stop the shutdown
$d = new_daemon(notify_fails => 1);
$d->poll_once() for 1 .. 2;
is($poweroffs, 1, 'shutdown happens even if the notification fails');

# nodes the UPS does not power are left alone
$d = new_daemon(node => 'pve1');
$d->poll_once() for 1 .. 3;
is($poweroffs, 0, 'a node not listed for the UPS does not shut down');

scenario(vars => $low, settings => $enabled);
$d = new_daemon();
$d->poll_once() for 1 .. 3;
is($poweroffs, 0, 'a UPS without a nodes list shuts nothing down');

# a brief dip that recovers does not trigger
scenario(vars => $low, ups => "\tnodes pve3\n", settings => $enabled);
$d = new_daemon();
$d->poll_once();
scenario(vars => $online, ups => "\tnodes pve3\n", settings => $enabled);
$d->poll_once();
scenario(vars => $low, ups => "\tnodes pve3\n", settings => $enabled);
$d->poll_once();
is($poweroffs, 0, 'condition must hold for two polls in a row');

# losing contact with the UPS never triggers
scenario(vars => $low, ups => "\tnodes pve3\n", settings => $enabled);
$d = new_daemon();
$d->poll_once();
$mock->stop();
$d->poll_once() for 1 .. 3;
is($poweroffs, 0, 'an unreachable UPS does not shut the node down');
undef $mock;

# above the limits: stays up
scenario(vars => $onbatt, ups => "\tnodes pve3\n", settings => $enabled);
$d = new_daemon();
$d->poll_once() for 1 .. 3;
is($poweroffs, 0, 'on battery but above the limits: no shutdown');

$mock->stop();

done_testing();
