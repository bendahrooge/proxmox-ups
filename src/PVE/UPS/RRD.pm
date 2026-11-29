package PVE::UPS::RRD;

# History storage. One RRD file per UPS, written directly (one small update
# per poll, so rrdcached is not needed).

use strict;
use warnings;

use PVE::UPS::Status;

my $step = 60;
my $heartbeat = 120;

# Consolidation steps match the resolutions the Proxmox GUI asks for
# (hour: 1 min, day: 30 min, week: 3 h, month: 12 h, year: 1 week).
my @rra_def = (
    [1, 1440],     # 1 min for 1 day
    [30, 1440],    # 30 min for 30 days
    [180, 1440],   # 3 h for 180 days
    [720, 1440],   # 12 h for 2 years
    [10080, 570],  # 1 week for ~11 years
);

# timeframe => [resolution in seconds, number of points]
my $timeframes = {
    hour => [60, 70],
    day => [60 * 30, 70],
    week => [60 * 180, 70],
    month => [60 * 720, 70],
    year => [60 * 10080, 70],
};

sub timeframe_names {
    return sort keys %$timeframes;
}

sub _check_error {
    my ($what) = @_;
    my $err = RRDs::error();
    die "RRD $what failed: $err\n" if $err;
    return;
}

sub create {
    my ($file) = @_;

    require RRDs;

    my @args = ($file, '--step', $step);
    push @args, "DS:$_:GAUGE:$heartbeat:U:U" for PVE::UPS::Status::metric_names();
    for my $cf (qw(AVERAGE MAX)) {
        push @args, "RRA:$cf:0.5:$_->[0]:$_->[1]" for @rra_def;
    }

    RRDs::create(@args);
    _check_error('create');

    return;
}

sub update {
    my ($file, $metrics, $time) = @_;

    require RRDs;

    create($file) if !-e $file;

    my @names = PVE::UPS::Status::metric_names();
    my $values = join(':', map { $metrics->{$_} // 'U' } @names);

    RRDs::update($file, '--template', join(':', @names), ($time // 'N') . ":$values");
    _check_error('update');

    return;
}

# Returns a list of { time => epoch, <metric> => value, ... } rows, the same
# shape the Proxmox rrddata API calls return.
sub fetch {
    my ($file, $timeframe, $cf) = @_;

    require RRDs;

    my $tf = $timeframes->{$timeframe} or die "unknown timeframe '$timeframe'\n";
    $cf //= 'AVERAGE';
    die "unknown consolidation function '$cf'\n" if $cf !~ /^(AVERAGE|MAX)$/;

    return [] if !-e $file;

    my ($reso, $count) = @$tf;
    my $ctime = $reso * int(time() / $reso);
    my $req_start = $ctime - $reso * $count;

    my ($start, $got_step, $names, $data) =
        RRDs::fetch($file, $cf, '-s', $req_start, '-r', $reso, '-e', $ctime - $reso);
    _check_error('fetch');

    # Right after a step boundary the newest row stays unknown until the
    # daemon's next update reaches it, which the GUI draws as a missing point
    # at the right edge. Leave such rows out while the daemon is still
    # writing, so a real outage (no updates) still shows up as a gap.
    my $last = RRDs::last($file);
    _check_error('last');
    my $updating = time() - $last <= $heartbeat;

    my $res = [];
    my $time = $start;
    for my $row (@$data) {
        last if $updating && $time > $last;
        my $entry = { time => $time };
        $time += $got_step;
        for my $i (0 .. $#$names) {
            my $value = $row->[$i];
            $entry->{ $names->[$i] } = $value + 0 if defined($value);
        }
        push @$res, $entry;
    }

    return $res;
}

1;
