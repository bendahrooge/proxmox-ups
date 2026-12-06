use strict;
use warnings;

use File::Temp qw(tempdir);
use Test::More;

use PVE::UPS::EventLog;

my $dir = tempdir(CLEANUP => 1);
my $log = "$dir/events.log";

is_deeply(PVE::UPS::EventLog::list($log), [], 'missing log reads as empty');

my $rec = PVE::UPS::EventLog::record(
    'rack1', 'commlost',
    { ok => 0, error => 'connection refused', status => 'OB', metrics => { charge => 90, runtime => 600 } },
    undef, 1000,
);
is_deeply(
    $rec,
    {
        time => 1000,
        ups => 'rack1',
        event => 'commlost',
        severity => 'warning',
        message => 'Communication with the UPS lost',
        details => 'connection refused',
        status => 'OB',
        charge => 90,
        runtime => 600,
    },
    'record',
);

$rec = PVE::UPS::EventLog::record('rack1', 'shutdown', {}, { reason => 'charge 10% <= 15%' }, 1);
is($rec->{severity}, 'error', 'shutdown is an error');
is($rec->{details}, 'charge 10% <= 15%', 'shutdown reason');

for my $i (1 .. 5) {
    PVE::UPS::EventLog::append($log, { time => $i, ups => $i % 2 ? 'a' : 'b', event => 'onbatt' });
}
is_deeply([map { $_->{time} } @{ PVE::UPS::EventLog::list($log) }], [5, 4, 3, 2, 1], 'newest first');
is_deeply([map { $_->{time} } @{ PVE::UPS::EventLog::list($log, ups => 'a') }], [5, 3, 1], 'ups filter');
is_deeply([map { $_->{time} } @{ PVE::UPS::EventLog::list($log, limit => 2) }], [5, 4], 'limit');
is_deeply([map { $_->{time} } @{ PVE::UPS::EventLog::list($log, since => 3) }], [5, 4, 3], 'since');

# a line cut short is skipped
open(my $fh, '>>', $log) or die $!;
print $fh "{\"time\":6,\"ups\"\n";
close($fh);
is(scalar(@{ PVE::UPS::EventLog::list($log) }), 5, 'broken line skipped');

# the log is trimmed to the newest entries
{
    local $PVE::UPS::EventLog::MAX_ENTRIES = 10;
    PVE::UPS::EventLog::append($log, { time => $_, ups => 'a', event => 'onbatt' }) for 7 .. 120;
    my $list = PVE::UPS::EventLog::list($log);
    ok(@$list <= 110, 'log was trimmed');
    is($list->[0]->{time}, 120, 'newest entry kept');
}

done_testing();
