package PVE::UPS::Cluster;

# Small helpers around the cluster membership file. Every node runs the
# daemon and sees the same UPS events, so exactly one node has to be picked
# to send the notification for an event.

use strict;
use warnings;

use JSON::PP;

# Reads /etc/pve/.members. Returns undef when it is not available.
sub read_members {
    my ($path) = @_;

    $path //= '/etc/pve/.members';
    open(my $fh, '<', $path) or return undef;
    local $/ = undef;
    my $raw = <$fh>;
    close($fh);

    my $members = eval { JSON::PP->new->decode($raw) };
    return ref($members) eq 'HASH' ? $members : undef;
}

sub nodename {
    my ($members) = @_;
    return $members ? $members->{nodename} : undef;
}

# Is this node the one that reports events for the UPS at $host?
#
# - a UPS on a loopback address is local to every node that sees it
# - a UPS served by a cluster node is reported by that node
# - any other UPS (network card, external NUT server) is reported by the
#   first online node in name order
# - without membership information (single node, cluster filesystem down)
#   this node reports, since a duplicate is better than silence
sub is_reporter {
    my ($host, $members) = @_;

    return 1 if $host =~ /^(127\.|::1$|localhost$)/;
    return 1 if !$members || !$members->{nodename};

    my $self = $members->{nodename};
    my $list = $members->{nodelist};
    return 1 if ref($list) ne 'HASH' || !%$list;

    for my $node (keys %$list) {
        my $ip = $list->{$node}->{ip} // '';
        return $node eq $self ? 1 : 0 if $host eq $ip || $host eq $node;
    }

    my @online = sort grep { $list->{$_}->{online} } keys %$list;
    return 1 if !@online;
    return $online[0] eq $self ? 1 : 0;
}

1;
