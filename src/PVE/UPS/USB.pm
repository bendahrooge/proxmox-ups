package PVE::UPS::USB;

# Parses the output of "nut-scanner -U", which lists USB UPS devices in the
# ups.conf format:
#
#   [nutdev1]
#       driver = "usbhid-ups"
#       vendorid = "051D"
#       serial = "0B2451L03452"

use strict;
use warnings;

my $wanted = { map { $_ => 1 } qw(driver vendorid productid vendor product serial bus device) };

sub parse_scan {
    my ($text) = @_;

    my $res = [];
    my $current;

    for my $line (split(/\n/, $text // '')) {
        if ($line =~ /^\s*\[[^\]]+\]\s*$/) {
            $current = {};
            push @$res, $current;
        } elsif ($current && $line =~ /^\s*([A-Za-z]+)\s*=\s*"(.*)"\s*$/) {
            my ($key, $value) = ($1, $2);
            next if !$wanted->{$key};
            $value =~ s/^\s+|\s+$//g;
            $current->{$key} = $value if length($value);
        }
    }

    return $res;
}

1;
