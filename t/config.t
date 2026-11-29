use strict;
use warnings;

use File::Temp qw(tempdir);
use Test::More;

use PVE::UPS::Config;

my $cfg = PVE::UPS::Config::parse(<<"EOF");
# comment
ups: rack1
\thost 192.168.1.10
\tport 3494
\tupsname apc
\tcomment APC in rack 1

ups: local
EOF

is_deeply(
    $cfg->{ups}->{rack1},
    { host => '192.168.1.10', port => 3494, upsname => 'apc', comment => 'APC in rack 1' },
    'full section',
);
is_deeply(
    $cfg->{ups}->{local},
    { host => '127.0.0.1', port => 3493, upsname => 'local' },
    'defaults',
);

my @bad = (
    ["ups: 1bad\n", qr/line 1: invalid UPS id/],
    ["foo: x\n", qr/line 1: unknown section type/],
    ["\thost x\n", qr/line 1: property outside/],
    ["ups: a\n\tbogus 1\n", qr/line 2: unknown property/],
    ["ups: a\n\tport 99999\n", qr/line 2: invalid value for 'port'/],
    ["ups: a\nups: a\n", qr/line 2: duplicate UPS id/],
    ["ups: a\n\thost x\n\thost y\n", qr/line 3: duplicate property/],
    ["garbage\n", qr/line 1: syntax error/],
);
for my $case (@bad) {
    eval { PVE::UPS::Config::parse($case->[0]) };
    like($@, $case->[1], "rejects: " . ($case->[0] =~ s/\s+/ /gr));
}

# load() with cache handling
my $dir = tempdir(CLEANUP => 1);
my ($path, $cache, $marker) = ("$dir/ups.cfg", "$dir/cache", "$dir/.version");
my %args = (path => $path, cache => $cache, marker => $marker);

sub put {
    my ($file, $text) = @_;
    open(my $fh, '>', $file) or die $!;
    print $fh $text;
    close($fh);
}

put($marker, '');
my ($c, $source) = PVE::UPS::Config::load(%args);
is($source, 'none', 'no config at all');
is_deeply($c->{ups}, {}, 'empty config');

put($path, "ups: a\n");
($c, $source) = PVE::UPS::Config::load(%args);
is($source, 'cluster', 'reads the cluster copy');
ok(-e $cache, 'cache was written');

unlink($path, $marker);
($c, $source) = PVE::UPS::Config::load(%args);
is($source, 'cache', 'falls back to the cache when the cluster filesystem is gone');
ok($c->{ups}->{a}, 'cached config has the UPS');

put($marker, '');
($c, $source) = PVE::UPS::Config::load(%args);
is($source, 'none', 'config really deleted');
ok(!-e $cache, 'cache was dropped');

put($path, "ups: a\n\tbogus 1\n");
eval { PVE::UPS::Config::load(%args) };
like($@, qr/unknown property/, 'broken cluster copy is an error, not a silent fallback');

done_testing();
