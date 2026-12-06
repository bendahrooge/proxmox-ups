package PVE::UPS::Notify;

# Sends UPS events through the Proxmox VE notification system, so they follow
# the targets and matchers configured under Datacenter -> Notifications.
# Matchers can use the metadata fields type=ups, ups=<id>, event=<name> and
# hostname=<node>.

use strict;
use warnings;

# event => [severity, title]
my $events = {
    onbatt => ['warning', 'running on battery'],
    online => ['info', 'back on mains power'],
    lowbatt => ['error', 'battery is low'],
    replbatt => ['warning', 'battery needs replacement'],
    lowvolt => ['warning', 'input voltage low'],
    highvolt => ['warning', 'input voltage high'],
    voltok => ['info', 'input voltage back to normal'],
    overload => ['error', 'UPS overloaded'],
    overloadok => ['info', 'UPS no longer overloaded'],
    commlost => ['warning', 'communication lost'],
    commok => ['info', 'communication restored'],
    shutdown => ['error', 'shutting down node'],
    'shutdown-dryrun' => ['warning', 'node shutdown would start now (dry run)'],
    test => ['info', 'test notification'],
};

sub known_event {
    my ($event) = @_;
    return exists $events->{$event};
}

sub _fmt {
    my ($value, $unit) = @_;
    return defined($value) ? "$value$unit" : 'unknown';
}

# Builds everything that goes into a notification. Kept separate from
# sending so it can be tested without Proxmox.
sub build {
    my ($event, $id, $entry, $extra) = @_;

    my $def = $events->{$event} or die "unknown event '$event'\n";
    my ($severity, $title) = @$def;

    $entry //= {};
    $extra //= {};
    my $metrics = $entry->{metrics} // {};
    my $info = $entry->{info} // {};

    my $message = "UPS '$id': $title.";
    $message .= " Reason: $extra->{reason}." if defined($extra->{reason});
    $message .= " Error: $entry->{error}" if $event eq 'commlost' && defined($entry->{error});

    my $runtime = defined($metrics->{runtime}) ? int($metrics->{runtime} / 60) . ' min' : 'unknown';
    my $model = join(' ', grep { defined($_) && length($_) } @$info{qw(manufacturer model)});

    my $data = {
        ups => $id,
        event => $event,
        title => $title,
        message => $message,
        status => defined($entry->{status}) && length($entry->{status}) ? $entry->{status} : 'unknown',
        charge => _fmt($metrics->{charge}, '%'),
        runtime => $runtime,
        load => _fmt($metrics->{load}, '%'),
        'input-voltage' => _fmt($metrics->{input_voltage}, ' V'),
        model => length($model) ? $model : 'unknown',
    };

    my $fields = {
        type => 'ups',
        ups => $id,
        event => $event,
    };

    return ($severity, $data, $fields);
}

sub send {
    my ($event, $id, $entry, $extra) = @_;

    my ($severity, $data, $fields) = build($event, $id, $entry, $extra);

    require PVE::INotify;
    require PVE::Notify;

    my $common = PVE::Notify::common_template_data();
    $data = { %$common, %$data };
    $fields->{hostname} = PVE::INotify::nodename();

    PVE::Notify::notify($severity, 'ups-event', $data, $fields);

    return;
}

1;
