package PVE::API2::UPS;

# API endpoints below /nodes/{node}/ups.
#
# Registered in the Proxmox API tree by pve-ups-patch.

use strict;
use warnings;

use JSON;

use PVE::Cluster;
use PVE::Exception qw(raise_param_exc);
use PVE::JSONSchema qw(get_standard_option);
use PVE::RESTHandler;
use PVE::RPCEnvironment;
use PVE::Tools;

use PVE::UPS::Config;
use PVE::UPS::EventLog;
use PVE::UPS::NUTClient;
use PVE::UPS::Notify;
use PVE::UPS::RRD;
use PVE::UPS::USB;

use base qw(PVE::RESTHandler);

my $state_path = '/run/pve-ups/status.json';
my $rrd_dir = '/var/lib/pve-ups/rrd';
my $event_log = '/var/lib/pve-ups/events.log';

my $ups_id_schema = {
    description => "The UPS identifier from ups.cfg.",
    type => 'string',
    pattern => '[A-Za-z][A-Za-z0-9_-]*',
    maxLength => 64,
};

my $read_state = sub {
    my $raw = eval { PVE::Tools::file_get_contents($state_path) };
    die "UPS status is not available, is pve-upsd running?\n" if !defined($raw);
    return decode_json($raw);
};

my $get_ups = sub {
    my ($id) = @_;
    my $state = $read_state->();
    my $entry = $state->{ups}->{$id}
        or raise_param_exc({ ups => "no such UPS '$id'" });
    return ($entry, $state);
};

__PACKAGE__->register_method({
    name => 'index',
    path => '',
    method => 'GET',
    description => "List the configured UPS devices with their current status.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => {
                ups => $ups_id_schema,
            },
            additionalProperties => 1,
        },
        links => [{ rel => 'child', href => 'dev/{ups}' }],
    },
    code => sub {
        my ($param) = @_;

        my $state = $read_state->();

        my $res = [];
        for my $id (sort keys %{ $state->{ups} }) {
            my $entry = { %{ $state->{ups}->{$id} }, ups => $id };
            delete $entry->{vars};
            push @$res, $entry;
        }

        return $res;
    },
});

__PACKAGE__->register_method({
    name => 'upsindex',
    path => 'dev/{ups}',
    method => 'GET',
    description => "Directory index for one UPS.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => {
                name => { type => 'string' },
            },
        },
        links => [{ rel => 'child', href => '{name}' }],
    },
    code => sub {
        my ($param) = @_;

        $get_ups->($param->{ups});

        return [{ name => 'config' }, { name => 'rrddata' }, { name => 'status' }];
    },
});

__PACKAGE__->register_method({
    name => 'status',
    path => 'dev/{ups}/status',
    method => 'GET',
    description => "Read the current status of one UPS, including all raw NUT variables.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
        },
    },
    returns => {
        type => 'object',
        additionalProperties => 1,
    },
    code => sub {
        my ($param) = @_;

        my ($entry, $state) = $get_ups->($param->{ups});

        return { %$entry, ups => $param->{ups}, updated => $state->{updated} };
    },
});

__PACKAGE__->register_method({
    name => 'rrddata',
    path => 'dev/{ups}/rrddata',
    method => 'GET',
    description => "Read the recorded history of one UPS.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
            timeframe => {
                description => "The time frame to return.",
                type => 'string',
                enum => [PVE::UPS::RRD::timeframe_names()],
            },
            cf => {
                description => "The RRD consolidation function.",
                type => 'string',
                enum => ['AVERAGE', 'MAX'],
                optional => 1,
            },
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => {},
        },
    },
    code => sub {
        my ($param) = @_;

        my $id = $param->{ups};
        $get_ups->($id);

        return PVE::UPS::RRD::fetch("$rrd_dir/$id.rrd", $param->{timeframe}, $param->{cf});
    },
});

__PACKAGE__->register_method({
    name => 'events',
    path => 'events',
    method => 'GET',
    description => "List the UPS events this node has seen (power loss, low battery,"
        . " communication loss, ...), newest first.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => {
                %$ups_id_schema,
                description => "Only list the events of this UPS.",
                optional => 1,
            },
            limit => {
                description => "Return at most this many events.",
                type => 'integer',
                minimum => 1,
                maximum => $PVE::UPS::EventLog::MAX_ENTRIES,
                default => 200,
                optional => 1,
            },
            since => {
                description => "Only list events at or after this time (UNIX epoch).",
                type => 'integer',
                minimum => 0,
                optional => 1,
            },
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => {
                time => { type => 'integer', description => "When it happened (UNIX epoch)." },
                ups => $ups_id_schema,
                event => { type => 'string' },
                severity => { type => 'string', enum => ['info', 'warning', 'error'] },
                message => { type => 'string' },
                details => { type => 'string', optional => 1 },
            },
            additionalProperties => 1,
        },
    },
    code => sub {
        my ($param) = @_;

        return PVE::UPS::EventLog::list(
            $event_log,
            ups => $param->{ups},
            limit => $param->{limit} // 200,
            since => $param->{since},
        );
    },
});

# --- settings ---------------------------------------------------------------

my $config_path = '/etc/pve/ups.cfg';

my $read_config = sub {
    my $text = -e $config_path ? PVE::Tools::file_get_contents($config_path) : '';
    return PVE::UPS::Config::parse($text, $config_path);
};

# Runs $code->($cfg) under a cluster-wide lock and writes the result back.
my $modify_config = sub {
    my ($code) = @_;

    PVE::Cluster::cfs_lock_domain(
        'pve-ups',
        10,
        sub {
            my $cfg = $read_config->();
            $code->($cfg);
            PVE::Tools::file_set_contents($config_path, PVE::UPS::Config::serialize($cfg));
        },
    );
    die $@ if $@;

    return;
};

my $settings_schema = {
    notify => {
        description => "Send notifications for UPS events.",
        type => 'boolean',
        optional => 1,
    },
    'notify-events' => {
        description => "Comma separated list of events to notify about. Known events: "
            . join(', ', @PVE::UPS::Config::EVENTS) . ". Use 'none' for no event.",
        type => 'string',
        pattern => '(?:none|[a-z]+(?:,[a-z]+)*)',
        optional => 1,
    },
    'shutdown-mode' => {
        description => "What to do when a shutdown condition is met: nothing, only log and"
            . " notify (dry-run), or shut the node down.",
        type => 'string',
        enum => [@PVE::UPS::Config::SHUTDOWN_MODES],
        optional => 1,
    },
    'shutdown-runtime' => {
        description => "Shut down when the UPS reports this many minutes of runtime left"
            . " or less. 0 disables the condition.",
        type => 'integer',
        minimum => 0,
        maximum => 1440,
        optional => 1,
    },
    'shutdown-charge' => {
        description => "Shut down when the battery charge is at or below this percentage."
            . " 0 disables the condition.",
        type => 'integer',
        minimum => 0,
        maximum => 100,
        optional => 1,
    },
    'shutdown-timer' => {
        description => "Shut down after this many minutes on battery. 0 disables the condition.",
        type => 'integer',
        minimum => 0,
        maximum => 1440,
        optional => 1,
    },
    'shutdown-lowbatt' => {
        description => "Shut down when the UPS itself signals a low battery.",
        type => 'boolean',
        optional => 1,
    },
};

my $settings_result = sub {
    my ($settings) = @_;

    my $res = {};
    for my $key (keys %$settings_schema) {
        my $value = $settings->{$key};
        $value += 0 if $settings_schema->{$key}->{type} ne 'string';
        $res->{$key} = $value;
    }

    return $res;
};

__PACKAGE__->register_method({
    name => 'get_config',
    path => 'config',
    method => 'GET',
    description => "Read the cluster-wide notification and shutdown settings.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'object',
        properties => $settings_schema,
    },
    code => sub {
        my ($param) = @_;

        return $settings_result->($read_config->()->{settings});
    },
});

__PACKAGE__->register_method({
    name => 'set_config',
    path => 'config',
    method => 'PUT',
    description => "Change the cluster-wide notification and shutdown settings.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            %$settings_schema,
        },
    },
    returns => { type => 'null' },
    code => sub {
        my ($param) = @_;

        $modify_config->(sub {
            my ($cfg) = @_;

            for my $key (keys %$settings_schema) {
                next if !defined($param->{$key});
                my $value = $param->{$key};
                if ($settings_schema->{$key}->{type} eq 'boolean') {
                    $value = $value ? 1 : 0;
                } elsif ($key eq 'notify-events' && $value eq 'none') {
                    $value = '';
                }
                eval { PVE::UPS::Config::check_property('settings', $key, $value) };
                raise_param_exc({ $key => $@ }) if $@;
                $cfg->{settings}->{$key} = $value;
            }
        });

        return undef;
    },
});

__PACKAGE__->register_method({
    name => 'test_notify',
    path => 'test-notify',
    method => 'POST',
    description => "Send a test notification through the Proxmox VE notification system.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => { %$ups_id_schema, optional => 1 },
        },
    },
    returns => { type => 'null' },
    code => sub {
        my ($param) = @_;

        my $state = $read_state->();
        my $id = $param->{ups} // (sort keys %{ $state->{ups} })[0];
        die "no UPS configured\n" if !defined($id);
        my $entry = $state->{ups}->{$id}
            or raise_param_exc({ ups => "no such UPS '$id'" });

        PVE::UPS::Notify::send('test', $id, $entry);

        return undef;
    },
});

# --- managing UPS entries -----------------------------------------------------

my $ups_config_schema = {
    host => {
        description => "Host name or address of the NUT server (upsd) that serves the UPS."
            . " It must be reachable from every cluster node.",
        type => 'string',
        pattern => '[A-Za-z0-9_.:-]+',
        maxLength => 255,
        optional => 1,
    },
    port => {
        description => "TCP port of the NUT server.",
        type => 'integer',
        minimum => 1,
        maximum => 65535,
        optional => 1,
        default => 3493,
    },
    upsname => {
        description => "Name of the UPS on the NUT server. Defaults to the UPS identifier.",
        type => 'string',
        pattern => '[A-Za-z0-9_.-]+',
        maxLength => 64,
        optional => 1,
    },
    nodes => {
        description => "Comma separated list of the cluster nodes this UPS powers. Only these"
            . " nodes shut down when the shutdown policy triggers for the UPS.",
        type => 'string',
        format => 'pve-node-list',
        optional => 1,
    },
    comment => {
        description => "Description.",
        type => 'string',
        maxLength => 256,
        optional => 1,
    },
    disable => {
        description => "Stop monitoring this UPS.",
        type => 'boolean',
        optional => 1,
    },
};

# Copies the given properties into $ups after validating them.
my $apply_ups_params = sub {
    my ($ups, $param) = @_;

    for my $key (keys %$ups_config_schema) {
        next if !defined($param->{$key});
        my $value = $param->{$key};

        if ($key eq 'nodes') {
            my %known = map { $_ => 1 } @{ PVE::Cluster::get_nodelist() };
            my @list = sort(PVE::Tools::split_list($value));
            for my $node (@list) {
                raise_param_exc({ nodes => "no such cluster node '$node'" }) if !$known{$node};
            }
            $value = join(',', @list);
        } elsif ($key eq 'disable') {
            $value = $value ? 1 : 0;
        } elsif ($key eq 'comment') {
            $value =~ s/^\s+|\s+$//g;
        }

        if ($value eq '' || ($key eq 'disable' && !$value)) {
            delete $ups->{$key};
            next;
        }
        eval { PVE::UPS::Config::check_property('ups', $key, $value) };
        raise_param_exc({ $key => $@ }) if $@;
        $ups->{$key} = $value;
    }

    return;
};

my $ups_config_result = sub {
    my ($id, $ups) = @_;

    my $res = { %$ups, ups => $id };
    $res->{port} += 0;
    $res->{disable} = $res->{disable} ? 1 : 0;

    return $res;
};

__PACKAGE__->register_method({
    name => 'list_ups_config',
    path => 'dev',
    method => 'GET',
    description => "List every configured UPS, including disabled ones.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => { ups => $ups_id_schema },
            additionalProperties => 1,
        },
        links => [{ rel => 'child', href => '{ups}' }],
    },
    code => sub {
        my ($param) = @_;

        my $ups = $read_config->()->{ups};

        return [map { $ups_config_result->($_, $ups->{$_}) } sort keys %$ups];
    },
});

__PACKAGE__->register_method({
    name => 'create_ups',
    path => 'dev',
    method => 'POST',
    description => "Add a UPS that a NUT server already serves.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
            %$ups_config_schema,
            host => { %{ $ups_config_schema->{host} }, optional => 0 },
        },
    },
    returns => { type => 'null' },
    code => sub {
        my ($param) = @_;

        my $id = $param->{ups};

        $modify_config->(sub {
            my ($cfg) = @_;

            raise_param_exc({ ups => "UPS '$id' already exists" }) if $cfg->{ups}->{$id};

            my $ups = {};
            $apply_ups_params->($ups, $param);
            $ups->{port} //= 3493;
            $ups->{upsname} //= $id;
            $cfg->{ups}->{$id} = $ups;
        });

        return undef;
    },
});

__PACKAGE__->register_method({
    name => 'get_ups_config',
    path => 'dev/{ups}/config',
    method => 'GET',
    description => "Read the configuration of one UPS.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
        },
    },
    returns => {
        type => 'object',
        additionalProperties => 1,
    },
    code => sub {
        my ($param) = @_;

        my $id = $param->{ups};
        my $ups = $read_config->()->{ups}->{$id}
            or raise_param_exc({ ups => "no such UPS '$id'" });

        return $ups_config_result->($id, $ups);
    },
});

__PACKAGE__->register_method({
    name => 'set_ups_config',
    path => 'dev/{ups}/config',
    method => 'PUT',
    description => "Change the configuration of one UPS.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
            %$ups_config_schema,
            delete => {
                description => "A list of settings to delete: nodes, comment.",
                type => 'string',
                pattern => '(?:nodes|comment)(?:,(?:nodes|comment))*',
                optional => 1,
            },
        },
    },
    returns => { type => 'null' },
    code => sub {
        my ($param) = @_;

        my $id = $param->{ups};
        my @delete = PVE::Tools::split_list($param->{delete} // '');
        for my $key (@delete) {
            raise_param_exc({ delete => "cannot delete '$key'" }) if $key !~ /^(nodes|comment)$/;
            raise_param_exc({ delete => "cannot set and delete '$key' at the same time" })
                if defined($param->{$key});
        }

        $modify_config->(sub {
            my ($cfg) = @_;

            my $ups = $cfg->{ups}->{$id}
                or raise_param_exc({ ups => "no such UPS '$id'" });

            delete $ups->{$_} for @delete;
            $apply_ups_params->($ups, $param);
            # these two always have a value
            $ups->{port} //= 3493;
            $ups->{upsname} //= $id;
            raise_param_exc({ host => "a UPS needs a host" }) if !defined($ups->{host});
        });

        return undef;
    },
});

__PACKAGE__->register_method({
    name => 'delete_ups',
    path => 'dev/{ups}',
    method => 'DELETE',
    description => "Remove a UPS from the configuration. Its recorded history is kept on"
        . " each node unless 'purge' is set, which removes it on this node.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
            purge => {
                description => "Also delete the recorded history of the UPS on this node.",
                type => 'boolean',
                optional => 1,
                default => 0,
            },
        },
    },
    returns => { type => 'null' },
    code => sub {
        my ($param) = @_;

        my $id = $param->{ups};

        $modify_config->(sub {
            my ($cfg) = @_;

            raise_param_exc({ ups => "no such UPS '$id'" }) if !$cfg->{ups}->{$id};
            delete $cfg->{ups}->{$id};
        });

        # the id is restricted to [A-Za-z0-9_-] by the schema
        unlink("$rrd_dir/$id.rrd") if $param->{purge};

        return undef;
    },
});

__PACKAGE__->register_method({
    name => 'scan',
    path => 'scan',
    method => 'GET',
    description => "Ask a NUT server which UPS devices it serves. The connection is made"
        . " from this node.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            host => { %{ $ups_config_schema->{host} }, optional => 0 },
            port => $ups_config_schema->{port},
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => {
                upsname => { type => 'string' },
                description => { type => 'string' },
            },
        },
    },
    code => sub {
        my ($param) = @_;

        my $client = PVE::UPS::NUTClient->new(
            host => $param->{host},
            port => $param->{port} // 3493,
            timeout => 5,
        );
        my $list = $client->list_ups();
        $client->close();

        return [
            map { { upsname => $_, description => $list->{$_} } } sort keys %$list
        ];
    },
});

# --- USB UPS devices on this node ---------------------------------------------

__PACKAGE__->register_method({
    name => 'usb_scan',
    path => 'usb',
    method => 'GET',
    description => "List the USB UPS devices plugged into this node.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Audit']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'array',
        items => {
            type => 'object',
            properties => {
                driver => { type => 'string', optional => 1 },
                vendorid => { type => 'string', optional => 1 },
                productid => { type => 'string', optional => 1 },
                vendor => { type => 'string', optional => 1 },
                product => { type => 'string', optional => 1 },
                serial => { type => 'string', optional => 1 },
                bus => { type => 'string', optional => 1 },
                device => { type => 'string', optional => 1 },
            },
        },
    },
    code => sub {
        my ($param) = @_;

        die "nut-scanner not found, is nut-server installed?\n" if !-x '/usr/bin/nut-scanner';

        my $out = '';
        eval {
            PVE::Tools::run_command(
                ['/usr/bin/nut-scanner', '-U', '-q'],
                outfunc => sub { $out .= "$_[0]\n" },
                errfunc => sub { },    # notes about optional libraries
                timeout => 30,
            );
        };
        die "scanning for USB UPS devices failed: $@" if $@;

        return PVE::UPS::USB::parse_scan($out);
    },
});

__PACKAGE__->register_method({
    name => 'usb_setup',
    path => 'usb',
    method => 'POST',
    description => "Set up NUT for a USB UPS plugged into this node and add it to the"
        . " cluster configuration. Runs pve-ups-setup.",
    permissions => {
        check => ['perm', '/nodes/{node}', ['Sys.Modify']],
    },
    protected => 1,
    proxyto => 'node',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            ups => $ups_id_schema,
            driver => {
                description => "The NUT driver.",
                type => 'string',
                pattern => '[A-Za-z0-9_-]+',
                maxLength => 64,
                optional => 1,
                default => 'usbhid-ups',
            },
            serial => {
                description => "Only match the USB device with this serial number.",
                type => 'string',
                pattern => '[A-Za-z0-9_.-]+',
                maxLength => 128,
                optional => 1,
            },
            vendorid => {
                description => "Only match this USB vendor id.",
                type => 'string',
                pattern => '[0-9A-Fa-f]{4}',
                optional => 1,
            },
            productid => {
                description => "Only match this USB product id.",
                type => 'string',
                pattern => '[0-9A-Fa-f]{4}',
                optional => 1,
            },
            comment => {
                description => "Description.",
                type => 'string',
                pattern => '[^"\\\\\r\n]*',
                maxLength => 256,
                optional => 1,
            },
            nodes => $ups_config_schema->{nodes},
            force => {
                description => "Replace an existing NUT entry of the same name on this node.",
                type => 'boolean',
                optional => 1,
                default => 0,
            },
        },
    },
    returns => { type => 'string' },
    code => sub {
        my ($param) = @_;

        my $rpcenv = PVE::RPCEnvironment::get();
        my $authuser = $rpcenv->get_user();

        my $id = $param->{ups};
        my $node = $param->{node};

        die "pve-ups-setup not found\n" if !-x '/usr/sbin/pve-ups-setup';

        # fail early, before anything on the node is changed
        my $nodes;
        if (defined($param->{nodes})) {
            my $tmp = {};
            $apply_ups_params->($tmp, { nodes => $param->{nodes} });
            $nodes = $tmp->{nodes};
        }
        my $existing = $read_config->()->{ups}->{$id};
        raise_param_exc({ ups => "UPS '$id' already exists in the cluster configuration" })
            if $existing && !$param->{force};

        my $cmd = ['/usr/sbin/pve-ups-setup', '--name', $id];
        push @$cmd, '--driver', $param->{driver} if defined($param->{driver});
        for my $key (qw(serial vendorid productid)) {
            push @$cmd, "--$key", $param->{$key} if defined($param->{$key});
        }
        push @$cmd, '--desc', $param->{comment}
            if defined($param->{comment}) && length($param->{comment});
        push @$cmd, '--force' if $param->{force};

        # Other nodes read the UPS over the network. If upsd has no listen
        # address yet, use loopback plus this node's cluster address.
        my $upsd_conf = -e '/etc/nut/upsd.conf'
            ? PVE::Tools::file_get_contents('/etc/nut/upsd.conf')
            : '';
        if ($upsd_conf !~ /^\s*LISTEN\s/m) {
            my $ip = PVE::Cluster::remote_node_ip($node);
            push @$cmd, '--listen', '127.0.0.1', '--listen', $ip;
        }

        my $worker = sub {
            print "running: " . join(' ', @$cmd) . "\n\n";
            PVE::Tools::run_command($cmd);

            if (defined($nodes)) {
                $modify_config->(sub {
                    my ($cfg) = @_;
                    my $ups = $cfg->{ups}->{$id}
                        or die "UPS '$id' is missing from the cluster configuration\n";
                    $ups->{nodes} = $nodes;
                });
                print "\npowered nodes of '$id' set to: $nodes\n";
            }
        };

        return $rpcenv->fork_worker('upssetup', $id, $authuser, $worker);
    },
});

1;
