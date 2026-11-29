package MockUpsd;

# A tiny forked stand-in for NUT's upsd, serving canned variables.

use strict;
use warnings;

use IO::Socket::INET;

sub quote {
    my ($value) = @_;
    $value =~ s/(["\\])/\\$1/g;
    return "\"$value\"";
}

# $devices: { upsname => { desc => '...', vars => { ... } } }
sub start {
    my ($class, $devices) = @_;

    my $listen = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1',
        LocalPort => 0,
        Listen => 5,
        ReuseAddr => 1,
    ) or die "mock upsd: cannot listen: $!";
    my $port = $listen->sockport();

    my $pid = fork() // die "fork failed: $!";
    if ($pid == 0) {
        $SIG{PIPE} = 'IGNORE';
        while (my $conn = $listen->accept()) {
            while (defined(my $line = <$conn>)) {
                $line =~ s/\r?\n$//;
                if ($line eq 'LIST UPS') {
                    print $conn "BEGIN LIST UPS\n";
                    print $conn "UPS $_ " . quote($devices->{$_}->{desc} // '') . "\n"
                        for sort keys %$devices;
                    print $conn "END LIST UPS\n";
                } elsif ($line =~ /^LIST VAR (\S+)$/) {
                    my $name = $1;
                    if (my $dev = $devices->{$name}) {
                        print $conn "BEGIN LIST VAR $name\n";
                        print $conn "VAR $name $_ " . quote($dev->{vars}->{$_}) . "\n"
                            for sort keys %{ $dev->{vars} };
                        print $conn "END LIST VAR $name\n";
                    } else {
                        print $conn "ERR UNKNOWN-UPS\n";
                    }
                } elsif ($line eq 'LOGOUT') {
                    print $conn "OK Goodbye\n";
                    last;
                } else {
                    print $conn "ERR UNKNOWN-COMMAND\n";
                }
                $conn->flush();
            }
            close($conn);
        }
        exit(0);
    }
    close($listen);

    return bless { pid => $pid, port => $port }, $class;
}

sub port { return $_[0]->{port} }

sub stop {
    my ($self) = @_;
    my $pid = delete $self->{pid} or return;
    kill('TERM', $pid);
    waitpid($pid, 0);
    return;
}

sub DESTROY { $_[0]->stop() }

1;
