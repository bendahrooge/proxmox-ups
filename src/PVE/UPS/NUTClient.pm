package PVE::UPS::NUTClient;

# Minimal read-only client for the NUT (Network UPS Tools) upsd network
# protocol. Only uses core Perl modules so it can be tested anywhere.

use strict;
use warnings;

use IO::Socket::IP;
use IO::Select;

sub new {
    my ($class, %param) = @_;

    my $self = bless {
        host => $param{host} // '127.0.0.1',
        port => $param{port} // 3493,
        timeout => $param{timeout} // 5,
        buf => '',
    }, $class;

    return $self;
}

sub _connect {
    my ($self) = @_;

    return $self->{sock} if $self->{sock};

    my ($host, $port) = ($self->{host}, $self->{port});
    my $sock = IO::Socket::IP->new(
        PeerHost => $host,
        PeerPort => $port,
        Proto => 'tcp',
        Timeout => $self->{timeout},
    ) or die "cannot connect to upsd at $host:$port: $@\n";

    $self->{buf} = '';
    $self->{sock} = $sock;

    return $sock;
}

sub close {
    my ($self) = @_;

    my $sock = delete $self->{sock} or return;
    eval {
        local $SIG{PIPE} = 'IGNORE';
        syswrite($sock, "LOGOUT\n");
    };
    CORE::close($sock);
    $self->{buf} = '';

    return;
}

sub _send {
    my ($self, $data) = @_;

    my $sock = $self->_connect();
    local $SIG{PIPE} = 'IGNORE';

    my $off = 0;
    while ($off < length($data)) {
        my $n = syswrite($sock, $data, length($data) - $off, $off);
        die "write to upsd failed: $!\n" if !defined($n);
        $off += $n;
    }

    return;
}

sub _readline {
    my ($self) = @_;

    my $sock = $self->_connect();
    my $sel = IO::Select->new($sock);

    while ($self->{buf} !~ /\n/) {
        $sel->can_read($self->{timeout})
            or die "timeout waiting for upsd response\n";
        my $n = sysread($sock, $self->{buf}, 4096, length($self->{buf}));
        die "read from upsd failed: $!\n" if !defined($n);
        die "upsd closed the connection\n" if $n == 0;
    }

    $self->{buf} =~ s/^([^\n]*)\n//;
    my $line = $1;
    $line =~ s/\r$//;

    return $line;
}

# Runs "LIST <query>" and returns the lines between BEGIN and END.
sub _list {
    my ($self, $query) = @_;

    my $lines = eval {
        $self->_send("LIST $query\n");

        my $first = $self->_readline();
        die "upsd error: $1\n" if $first =~ /^ERR\s+(.*)$/;
        die "unexpected upsd response: $first\n" if $first ne "BEGIN LIST $query";

        my @res;
        while (1) {
            my $line = $self->_readline();
            last if $line eq "END LIST $query";
            die "upsd error: $1\n" if $line =~ /^ERR\s+(.*)$/;
            push @res, $line;
        }
        \@res;
    };
    if (my $err = $@) {
        # protocol state is unknown after a failure, start fresh next time
        if (my $sock = delete $self->{sock}) {
            CORE::close($sock);
        }
        $self->{buf} = '';
        die $err;
    }

    return $lines;
}

my $quoted_re = qr/"((?:[^"\\]|\\.)*)"/;

sub _unquote {
    my ($str) = @_;
    $str =~ s/\\(.)/$1/g;
    return $str;
}

# Returns { upsname => description }.
sub list_ups {
    my ($self) = @_;

    my $res = {};
    for my $line (@{ $self->_list('UPS') }) {
        if ($line =~ /^UPS (\S+) $quoted_re$/) {
            $res->{$1} = _unquote($2);
        }
    }

    return $res;
}

# Returns { 'battery.charge' => '100', ... } for one UPS.
sub list_vars {
    my ($self, $ups) = @_;

    die "invalid UPS name '$ups'\n" if $ups !~ /^[A-Za-z0-9_.-]+$/;

    my $res = {};
    for my $line (@{ $self->_list("VAR $ups") }) {
        if ($line =~ /^VAR \S+ (\S+) $quoted_re$/) {
            $res->{$1} = _unquote($2);
        }
    }

    return $res;
}

sub DESTROY {
    my ($self) = @_;
    $self->close();
}

1;
