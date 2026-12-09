// UPS panel for the Proxmox VE node view. Loaded after pvemanagerlib.js.

Ext.define('pve-ups-status', {
    extend: 'Ext.data.Model',
    idProperty: 'ups',
    fields: ['ups', 'ok', 'error', 'status', 'comment', 'metrics', 'info', 'nodes', 'shutdown'],
});

Ext.define('pve-ups-rrd', {
    extend: 'Ext.data.Model',
    fields: [
        'charge',
        'load',
        'power',
        'input_voltage',
        'battery_voltage',
        'on_battery',
        {
            name: 'runtime',
            // seconds to minutes
            convert: function (value) {
                return Ext.isNumeric(value) ? value / 60 : undefined;
            },
        },
        { type: 'date', dateFormat: 'timestamp', name: 'time' },
    ],
});

Ext.define('pve-ups-event', {
    extend: 'Ext.data.Model',
    fields: [
        'ups',
        'event',
        'severity',
        'message',
        'details',
        'status',
        'charge',
        'runtime',
        'input_voltage',
        { type: 'date', dateFormat: 'timestamp', name: 'time' },
    ],
});

// name of the setup task in the task log
if (Proxmox.Utils.override_task_descriptions) {
    Proxmox.Utils.override_task_descriptions({
        upssetup: ['UPS', gettext('Set up USB UPS')],
    });
}

Ext.define('PVE.node.UPSStatus', {
    extend: 'Ext.panel.Panel',
    alias: 'widget.pveNodeUPSStatus',

    title: gettext('Status'),
    bodyPadding: '15 5 10 5',
    // a table, like the Proxmox node summary: floated columns that add up to
    // exactly 100% wrap onto separate rows at fractional zoom levels
    layout: {
        type: 'table',
        columns: 2,
        tableAttrs: { style: { width: '100%', 'table-layout': 'fixed' } },
        tdAttrs: { style: { 'vertical-align': 'top' } },
    },
    defaults: {
        xtype: 'pmxInfoWidget',
        padding: '0 10 10 10',
        printBar: false,
    },

    items: [
        { itemId: 'state', title: gettext('Status'), iconCls: 'fa fa-fw fa-plug' },
        { itemId: 'model', title: gettext('Model'), iconCls: 'fa fa-fw fa-info' },
        {
            itemId: 'charge',
            title: gettext('Battery charge'),
            iconCls: 'fa fa-fw fa-battery-full',
            printBar: true,
            // a full battery is good: never colour the bar as "too high"
            warningThreshold: 2,
            criticalThreshold: 2,
        },
        {
            itemId: 'load',
            title: gettext('Load'),
            iconCls: 'fa fa-fw fa-tachometer',
            printBar: true,
        },
        { itemId: 'runtime', title: gettext('Runtime left'), iconCls: 'fa fa-fw fa-clock-o' },
        { itemId: 'power', title: gettext('Power'), iconCls: 'fa fa-fw fa-bolt' },
        {
            itemId: 'input_voltage',
            title: gettext('Input voltage'),
            iconCls: 'fa fa-fw fa-sign-in',
        },
        {
            itemId: 'battery_voltage',
            title: gettext('Battery voltage'),
            iconCls: 'fa fa-fw fa-battery-half',
        },
        {
            itemId: 'policy',
            title: gettext('Automatic shutdown'),
            iconCls: 'fa fa-fw fa-power-off',
            colspan: 2,
        },
    ],

    statics: {
        renderState: function (data) {
            if (!data.ok) {
                return gettext('Communication lost') + ': ' + (data.error || gettext('unknown'));
            }
            let parts = [];
            if (data.on_battery) {
                parts.push(gettext('On battery'));
            } else if (data.online) {
                parts.push(gettext('Online'));
            }
            let flags = {
                low_battery: gettext('Low battery'),
                charging: gettext('Charging'),
                replace_battery: gettext('Replace battery'),
                overload: gettext('Overload'),
                bypass: gettext('Bypass'),
                forced_shutdown: gettext('Shutdown in progress'),
            };
            Ext.Object.each(flags, function (key, text) {
                if (data[key]) {
                    parts.push(text);
                }
            });
            return parts.length ? parts.join(', ') : data.status || gettext('unknown');
        },

        renderPolicy: function (data) {
            let policy = data.shutdown || {};
            let modes = {
                disabled: gettext('Disabled'),
                'dry-run': gettext('Dry run (log and notify only)'),
                enabled: gettext('Enabled'),
            };
            let text = modes[policy.mode] || gettext('unknown');
            if (policy.mode && policy.mode !== 'disabled') {
                text +=
                    ' - ' +
                    (data.nodes
                        ? gettext('powered nodes') + ': ' + data.nodes.split(',').join(', ')
                        : gettext('no powered nodes set, so no node will shut down'));
            }
            if (policy.reason) {
                text +=
                    ' - ' +
                    (policy.triggered
                        ? gettext('triggered')
                        : gettext('condition met')) +
                    ': ' +
                    policy.reason;
            }
            return text;
        },

        renderRuntime: function (seconds) {
            if (!Ext.isNumeric(seconds)) {
                return '-';
            }
            let minutes = Math.floor(seconds / 60);
            if (minutes >= 60) {
                return Math.floor(minutes / 60) + ' h ' + (minutes % 60) + ' min';
            }
            return minutes + ' min';
        },
    },

    updateStatus: function (data) {
        let me = this;
        let self = PVE.node.UPSStatus;
        let metrics = (data.ok && data.metrics) || {};
        let info = data.info || {};

        // every value is inserted as HTML by the info widget; the strings come
        // from the UPS and the NUT server, so encode them
        let set = function (itemId, text, usage) {
            me.getComponent(itemId).updateValue(Ext.htmlEncode(String(text)), usage);
        };
        let num = function (value, unit) {
            return Ext.isNumeric(value) ? value + ' ' + unit : '-';
        };
        let fraction = function (value) {
            return Ext.isNumeric(value) ? value / 100 : 0;
        };

        me.setTitle(
            Ext.htmlEncode(
                gettext('Status') + ': ' + data.ups + (data.comment ? ' (' + data.comment + ')' : ''),
            ),
        );

        let model = [info.manufacturer, info.model].filter(Boolean).join(' ');
        set('state', self.renderState(data));
        set('model', model || '-');
        set('charge', num(metrics.charge, '%'), fraction(metrics.charge));
        set('load', num(metrics.load, '%'), fraction(metrics.load));
        set('runtime', self.renderRuntime(metrics.runtime));
        set('power', num(metrics.power, 'W'));
        set('input_voltage', num(metrics.input_voltage, 'V'));
        set('battery_voltage', num(metrics.battery_voltage, 'V'));
        set('policy', self.renderPolicy(data));
    },
});

Ext.define('PVE.node.UPSSettingsPanel', {
    extend: 'Proxmox.panel.InputPanel',
    alias: 'widget.pveNodeUPSSettingsPanel',

    statics: {
        events: [
            ['onbatt', gettext('Running on battery')],
            ['online', gettext('Back on mains power')],
            ['lowbatt', gettext('Battery is low')],
            ['replbatt', gettext('Battery needs replacement')],
            ['voltage', gettext('Input voltage low or high, and back to normal')],
            ['overload', gettext('UPS overloaded, and no longer overloaded')],
            ['commlost', gettext('Communication with the UPS lost')],
            ['commok', gettext('Communication restored')],
            ['shutdown', gettext('Node shutdown started (or would start, in a dry run)')],
        ],
    },

    // the API stores the events as one list; the form shows one box per event
    setValues: function (values) {
        let me = this;
        let selected = (values['notify-events'] || '').split(',');
        values = Ext.apply({}, values);
        PVE.node.UPSSettingsPanel.events.forEach(function (ev) {
            values['ev-' + ev[0]] = selected.includes(ev[0]) ? 1 : 0;
        });
        me.callParent([values]);
    },

    onGetValues: function (values) {
        let selected = [];
        PVE.node.UPSSettingsPanel.events.forEach(function (ev) {
            let value = values['ev-' + ev[0]];
            if (value === true || value === 1 || value === '1' || value === 'on') {
                selected.push(ev[0]);
            }
            delete values['ev-' + ev[0]];
        });
        values['notify-events'] = selected.length ? selected.join(',') : 'none';
        return values;
    },

    initComponent: function () {
        let me = this;

        let eventBoxes = PVE.node.UPSSettingsPanel.events.map(function (ev) {
            return {
                xtype: 'proxmoxcheckbox',
                name: 'ev-' + ev[0],
                boxLabel: ev[1],
                uncheckedValue: 0,
                hideLabel: true,
                margin: '0 0 0 20',
            };
        });

        let limit = function (name, label, unit, max) {
            return {
                xtype: 'fieldcontainer',
                fieldLabel: label,
                layout: 'hbox',
                items: [
                    {
                        xtype: 'proxmoxintegerfield',
                        name: name,
                        minValue: 0,
                        maxValue: max,
                        allowBlank: false,
                        width: 90,
                    },
                    {
                        xtype: 'displayfield',
                        value: unit + ' (0 = ' + gettext('off') + ')',
                        margin: '0 0 0 8',
                    },
                ],
            };
        };

        me.items = [
            {
                xtype: 'fieldset',
                title: gettext('Notifications'),
                items: [
                    {
                        xtype: 'proxmoxcheckbox',
                        name: 'notify',
                        boxLabel: gettext('Send notifications for these events') + ':',
                        uncheckedValue: 0,
                        hideLabel: true,
                    },
                ].concat(eventBoxes, [
                    {
                        xtype: 'displayfield',
                        userCls: 'pmx-hint',
                        value: gettext(
                            'Where they are sent is set under Datacenter - Notifications. Matchers can filter on the field type=ups.',
                        ),
                    },
                ]),
            },
            {
                xtype: 'fieldset',
                title: gettext('Automatic shutdown'),
                defaults: { labelWidth: 200 },
                items: [
                    {
                        xtype: 'proxmoxKVComboBox',
                        name: 'shutdown-mode',
                        fieldLabel: gettext('Mode'),
                        deleteEmpty: false,
                        allowBlank: false,
                        width: 470,
                        comboItems: [
                            ['disabled', gettext('Disabled')],
                            ['dry-run', gettext('Dry run (log and notify only)')],
                            ['enabled', gettext('Enabled (shut down powered nodes)')],
                        ],
                    },
                    limit('shutdown-runtime', gettext('Runtime left at or below'), gettext('minutes'), 1440),
                    limit('shutdown-charge', gettext('Battery charge at or below'), '%', 100),
                    limit('shutdown-timer', gettext('Time on battery reaches'), gettext('minutes'), 1440),
                    {
                        xtype: 'proxmoxcheckbox',
                        name: 'shutdown-lowbatt',
                        boxLabel: gettext('UPS signals a low battery'),
                        uncheckedValue: 0,
                        hideLabel: true,
                    },
                    {
                        xtype: 'displayfield',
                        userCls: 'pmx-hint',
                        value: gettext(
                            'While a UPS is on battery, each node it powers shuts itself down (guests first) as soon as one condition is met. Which nodes a UPS powers is set under "Manage UPS".',
                        ),
                    },
                ],
            },
        ];

        me.callParent();
    },
});

Ext.define('PVE.node.UPSSettings', {
    extend: 'Proxmox.window.Edit',
    alias: 'widget.pveNodeUPSSettings',

    subject: gettext('UPS settings'),
    width: 560,
    method: 'PUT',

    initComponent: function () {
        let me = this;

        if (!me.nodename) {
            throw 'no node name specified';
        }
        me.url = '/nodes/' + me.nodename + '/ups/config';
        me.items = [{ xtype: 'pveNodeUPSSettingsPanel' }];

        me.callParent();
        me.load();
    },
});

Ext.define('PVE.node.UPSEditPanel', {
    extend: 'Proxmox.panel.InputPanel',
    alias: 'widget.pveNodeUPSEditPanel',

    // set by the window
    isCreate: false,
    nodename: undefined,
    upsId: undefined,

    setValues: function (values) {
        values = Ext.apply({}, values);
        values.nodes = values.nodes ? values.nodes.split(',') : [];
        values.enable = values.disable ? 0 : 1;
        this.callParent([values]);
    },

    onGetValues: function (values) {
        let me = this;
        let toDelete = [];

        let nodes = values.nodes;
        if (Ext.isArray(nodes)) {
            nodes = nodes.join(',');
        }
        if (nodes) {
            values.nodes = nodes;
        } else {
            delete values.nodes;
            toDelete.push('nodes');
        }

        if (!values.comment) {
            delete values.comment;
            toDelete.push('comment');
        }

        // an empty NUT name means "same as the ID"
        if (!values.upsname) {
            if (me.isCreate) {
                delete values.upsname;
            } else {
                values.upsname = me.upsId;
            }
        }

        let enabled = values.enable;
        delete values.enable;
        values.disable = enabled === true || enabled === 1 || enabled === '1' || enabled === 'on' ? 0 : 1;

        if (!me.isCreate && toDelete.length) {
            values.delete = toDelete.join(',');
        }
        return values;
    },

    // asks the NUT server which UPS devices it serves and fills in the name
    detect: function () {
        let me = this;
        let host = me.down('[name=host]').getValue();
        let port = me.down('[name=port]').getValue() || 3493;
        if (!host) {
            Ext.Msg.alert(gettext('Error'), gettext('Enter the host of the NUT server first.'));
            return;
        }

        let nameField = me.down('[name=upsname]');
        Proxmox.Utils.API2Request({
            url: '/nodes/' + me.nodename + '/ups/scan',
            method: 'GET',
            params: { host: host, port: port },
            waitMsgTarget: me,
            failure: (response) => Ext.Msg.alert(gettext('Error'), response.htmlStatus),
            success: function (response) {
                let found = response.result.data || [];
                if (!found.length) {
                    Ext.Msg.alert(
                        gettext('Detect'),
                        gettext('The NUT server answered, but it serves no UPS.'),
                    );
                } else if (found.length === 1) {
                    nameField.setValue(found[0].upsname);
                } else {
                    Ext.create('Ext.menu.Menu', {
                        items: found.map(function (item) {
                            return {
                                // menu text is HTML, the values come from the NUT server
                                text: Ext.htmlEncode(
                                    item.upsname +
                                        (item.description ? ' (' + item.description + ')' : ''),
                                ),
                                handler: () => nameField.setValue(item.upsname),
                            };
                        }),
                    }).showBy(me.down('#detectButton'));
                }
            },
        });
    },

    initComponent: function () {
        let me = this;

        me.items = [
            me.isCreate
                ? {
                      xtype: 'proxmoxtextfield',
                      name: 'ups',
                      fieldLabel: 'ID',
                      allowBlank: false,
                      maxLength: 64,
                      regex: /^[A-Za-z][A-Za-z0-9_-]*$/,
                      regexText: gettext(
                          'Letters, digits, "-" and "_" only, starting with a letter.',
                      ),
                  }
                : {
                      xtype: 'displayfield',
                      fieldLabel: 'ID',
                      value: Ext.htmlEncode(me.upsId),
                  },
            {
                xtype: 'proxmoxtextfield',
                name: 'host',
                fieldLabel: gettext('NUT server'),
                allowBlank: false,
                emptyText: gettext('address reachable from every node'),
            },
            {
                xtype: 'proxmoxintegerfield',
                name: 'port',
                fieldLabel: gettext('Port'),
                value: 3493,
                minValue: 1,
                maxValue: 65535,
                allowBlank: false,
            },
            {
                xtype: 'fieldcontainer',
                fieldLabel: gettext('Name on the server'),
                layout: 'hbox',
                items: [
                    {
                        xtype: 'proxmoxtextfield',
                        name: 'upsname',
                        flex: 1,
                        emptyText: gettext('same as the ID'),
                        regex: /^[A-Za-z0-9_.-]+$/,
                    },
                    {
                        xtype: 'button',
                        itemId: 'detectButton',
                        text: gettext('Detect'),
                        margin: '0 0 0 5',
                        handler: () => me.detect(),
                    },
                ],
            },
            {
                xtype: 'pveNodeSelector',
                name: 'nodes',
                fieldLabel: gettext('Powered nodes'),
                multiSelect: true,
                allowBlank: true,
                autoSelect: false,
                emptyText: gettext('none'),
            },
            {
                xtype: 'proxmoxtextfield',
                name: 'comment',
                fieldLabel: gettext('Comment'),
                maxLength: 256,
            },
            {
                xtype: 'proxmoxcheckbox',
                name: 'enable',
                fieldLabel: gettext('Enable'),
                checked: true,
                uncheckedValue: 0,
            },
            {
                xtype: 'displayfield',
                userCls: 'pmx-hint',
                value: gettext(
                    'Powered nodes are the nodes that lose power when this UPS runs empty. Only they shut down for it.',
                ),
            },
        ];

        me.callParent();
    },
});

Ext.define('PVE.node.UPSEdit', {
    extend: 'Proxmox.window.Edit',
    alias: 'widget.pveNodeUPSEdit',

    subject: 'UPS',
    width: 520,
    fieldDefaults: { labelWidth: 140 },

    initComponent: function () {
        let me = this;

        if (!me.nodename) {
            throw 'no node name specified';
        }
        me.isCreate = !me.ups;
        let base = '/nodes/' + me.nodename + '/ups/dev';
        if (me.isCreate) {
            me.url = base;
            me.method = 'POST';
        } else {
            me.url = base + '/' + encodeURIComponent(me.ups) + '/config';
            me.method = 'PUT';
        }
        me.items = [
            {
                xtype: 'pveNodeUPSEditPanel',
                isCreate: me.isCreate,
                nodename: me.nodename,
                upsId: me.ups,
            },
        ];

        me.callParent();

        if (!me.isCreate) {
            me.load();
        }
    },
});

Ext.define('PVE.node.UPSUsbPanel', {
    extend: 'Proxmox.panel.InputPanel',
    alias: 'widget.pveNodeUPSUsbPanel',

    // set by the window
    nodename: undefined,

    deviceLabel: function (dev) {
        let name = [dev.vendor, dev.product].filter(Boolean).join(' ') || gettext('Unknown UPS');
        let extra = dev.serial
            ? gettext('serial') + ' ' + dev.serial
            : 'USB ' + (dev.vendorid || '?') + ':' + (dev.productid || '?');
        return name + ' (' + extra + ')';
    },

    // asks the selected node which USB UPS devices are plugged into it
    loadDevices: function (node) {
        let me = this;
        let combo = me.down('#device');
        let info = me.down('#deviceInfo');

        me.selectedDevice = undefined;
        combo.clearValue();
        combo.getStore().removeAll();
        info.setValue('');
        if (!node) {
            return;
        }
        combo.setEmptyText(gettext('Scanning') + '...');

        Proxmox.Utils.API2Request({
            url: '/nodes/' + node + '/ups/usb',
            method: 'GET',
            failure: function (response) {
                combo.setEmptyText(gettext('Scan failed'));
                Ext.Msg.alert(gettext('Error'), response.htmlStatus);
            },
            success: function (response) {
                // ignore the answer for a node the user already moved away from
                if (me.down('[name=node]').getValue() !== node) {
                    return;
                }
                let found = response.result.data || [];
                me.devices = found;
                combo.getStore().loadData(
                    found.map((dev, index) => ({ index: index, label: me.deviceLabel(dev) })),
                );
                if (found.length) {
                    combo.setEmptyText(gettext('Select a device'));
                    combo.setValue(0);
                } else {
                    combo.setEmptyText(gettext('No USB UPS found on this node'));
                }
            },
        });
    },

    selectDevice: function (index) {
        let me = this;
        let dev = (me.devices || [])[index];
        me.selectedDevice = dev;

        let info = me.down('#deviceInfo');
        if (!dev) {
            info.setValue('');
            return;
        }
        let parts = [gettext('Driver') + ': ' + (dev.driver || 'usbhid-ups')];
        if (dev.vendorid && dev.productid) {
            parts.push('USB ID: ' + dev.vendorid + ':' + dev.productid);
        }
        if (dev.bus) {
            parts.push(gettext('Bus') + ' ' + dev.bus);
        }
        // display fields show HTML, and these strings come from the device
        info.setValue(Ext.htmlEncode(parts.join(', ')));

        let comment = me.down('[name=comment]');
        if (!comment.getValue() || comment.autoFilled) {
            let text = [dev.vendor, dev.product].filter(Boolean).join(' ');
            comment.setValue(text.replace(/["\\]/g, '').substring(0, 200));
            comment.autoFilled = true;
        }
    },

    onGetValues: function (values) {
        let me = this;

        // the node is part of the URL, not a parameter
        me.targetNode = values.node;
        delete values.node;

        let dev = me.selectedDevice || {};
        values.driver = dev.driver || 'usbhid-ups';
        ['serial', 'vendorid', 'productid'].forEach(function (key) {
            if (dev[key]) {
                values[key] = dev[key];
            }
        });

        let nodes = values.nodes;
        if (Ext.isArray(nodes)) {
            nodes = nodes.join(',');
        }
        if (nodes) {
            values.nodes = nodes;
        } else {
            delete values.nodes;
        }
        if (!values.comment) {
            delete values.comment;
        }
        let force = values.force;
        if (force === true || force === 1 || force === '1' || force === 'on') {
            values.force = 1;
        } else {
            delete values.force;
        }

        return values;
    },

    initComponent: function () {
        let me = this;

        me.items = [
            {
                xtype: 'pveNodeSelector',
                name: 'node',
                fieldLabel: gettext('Node'),
                value: me.nodename,
                allowBlank: false,
                autoSelect: false,
                listeners: {
                    change: function (field, value) {
                        me.loadDevices(value);
                        let nodes = me.down('[name=nodes]');
                        if (value && (!nodes.getValue() || !nodes.getValue().length || nodes.autoFilled)) {
                            nodes.setValue([value]);
                            nodes.autoFilled = true;
                        }
                    },
                },
            },
            {
                xtype: 'combobox',
                itemId: 'device',
                fieldLabel: gettext('USB device'),
                submitValue: false,
                editable: false,
                allowBlank: false,
                queryMode: 'local',
                store: { fields: ['index', 'label'] },
                valueField: 'index',
                displayField: 'label',
                // the list shows HTML, and the label comes from the device
                listConfig: { getInnerTpl: () => '{label:htmlEncode}' },
                listeners: {
                    change: (field, value) => me.selectDevice(value),
                },
            },
            {
                xtype: 'displayfield',
                itemId: 'deviceInfo',
                fieldLabel: ' ',
                labelSeparator: '',
                value: '',
            },
            {
                xtype: 'proxmoxtextfield',
                name: 'ups',
                fieldLabel: 'ID',
                allowBlank: false,
                maxLength: 64,
                regex: /^[A-Za-z][A-Za-z0-9_-]*$/,
                regexText: gettext('Letters, digits, "-" and "_" only, starting with a letter.'),
            },
            {
                xtype: 'proxmoxtextfield',
                name: 'comment',
                fieldLabel: gettext('Comment'),
                maxLength: 256,
                regex: /^[^"\\]*$/,
                regexText: gettext('Quotes and backslashes are not allowed.'),
                listeners: {
                    // typing turns off the automatic description
                    change: function (field) {
                        if (field.hasFocus) {
                            field.autoFilled = false;
                        }
                    },
                },
            },
            {
                xtype: 'pveNodeSelector',
                name: 'nodes',
                fieldLabel: gettext('Powered nodes'),
                multiSelect: true,
                allowBlank: true,
                autoSelect: false,
                emptyText: gettext('none'),
                // starts as the node the UPS is plugged into
                value: [me.nodename],
                autoFilled: true,
                listeners: {
                    change: function (field) {
                        if (field.hasFocus) {
                            field.autoFilled = false;
                        }
                    },
                },
            },
            {
                xtype: 'proxmoxcheckbox',
                name: 'force',
                fieldLabel: gettext('Replace'),
                boxLabel: gettext('Replace an entry of the same ID on that node'),
                uncheckedValue: 0,
            },
            {
                xtype: 'displayfield',
                userCls: 'pmx-hint',
                value: gettext(
                    'This sets up NUT on the selected node (driver for the device, read-only network access for the other nodes) and adds the UPS to the cluster. It does not touch the UPS itself.',
                ),
            },
        ];

        me.callParent();

        // the change listener only fires for later changes
        me.on('afterrender', () => me.loadDevices(me.nodename), me, { single: true });
    },
});

Ext.define('PVE.node.UPSUsbSetup', {
    extend: 'Proxmox.window.Edit',
    alias: 'widget.pveNodeUPSUsbSetup',

    subject: gettext('USB UPS'),
    isCreate: true,
    isAdd: true,
    method: 'POST',
    width: 560,
    fieldDefaults: { labelWidth: 130 },
    // the setup runs as a task; show its output
    showTaskViewer: true,

    submitUrl: function (url, values) {
        return '/nodes/' + this.down('pveNodeUPSUsbPanel').targetNode + '/ups/usb';
    },

    initComponent: function () {
        let me = this;

        if (!me.nodename) {
            throw 'no node name specified';
        }
        me.url = '/nodes/' + me.nodename + '/ups/usb';
        me.items = [{ xtype: 'pveNodeUPSUsbPanel', nodename: me.nodename }];

        me.callParent();
    },
});

Ext.define('PVE.node.UPSManage', {
    extend: 'Ext.window.Window',
    alias: 'widget.pveNodeUPSManage',

    title: gettext('Manage UPS'),
    modal: true,
    width: 860,
    height: 420,
    layout: 'fit',

    initComponent: function () {
        let me = this;

        if (!me.nodename) {
            throw 'no node name specified';
        }
        let base = '/nodes/' + me.nodename + '/ups/dev';

        let store = Ext.create('Ext.data.Store', {
            fields: ['ups', 'host', 'port', 'upsname', 'nodes', 'comment', 'disable'],
            proxy: { type: 'proxmox', url: '/api2/json' + base },
            sorters: 'ups',
        });
        let reload = () => store.load();

        let selected = function () {
            return me.down('grid').getSelection()[0];
        };
        let edit = function () {
            let rec = selected();
            if (!rec) {
                return;
            }
            Ext.create('PVE.node.UPSEdit', {
                nodename: me.nodename,
                ups: rec.get('ups'),
                autoShow: true,
                listeners: { destroy: reload },
            });
        };
        let remove = function () {
            let rec = selected();
            if (!rec) {
                return;
            }
            let id = rec.get('ups');
            Ext.Msg.confirm(
                gettext('Confirm'),
                Ext.htmlEncode(
                    Ext.String.format(
                        gettext("Remove UPS '{0}'? Its recorded history is kept."),
                        id,
                    ),
                ),
                function (answer) {
                    if (answer !== 'yes') {
                        return;
                    }
                    Proxmox.Utils.API2Request({
                        url: base + '/' + encodeURIComponent(id),
                        method: 'DELETE',
                        waitMsgTarget: me,
                        callback: reload,
                        failure: (response) =>
                            Ext.Msg.alert(gettext('Error'), response.htmlStatus),
                    });
                },
            );
        };

        // grid cells are HTML, and these values are typed by people
        let text = (value) => Ext.htmlEncode(value === undefined || value === null ? '' : value);

        me.items = [
            {
                xtype: 'grid',
                store: store,
                border: false,
                emptyText: gettext('No UPS is configured.'),
                viewConfig: { deferEmptyText: false },
                tbar: [
                    {
                        text: gettext('Add USB UPS'),
                        iconCls: 'fa fa-fw fa-usb',
                        handler: function () {
                            Ext.create('PVE.node.UPSUsbSetup', {
                                nodename: me.nodename,
                                autoShow: true,
                                // fires once the task viewer is closed as well
                                listeners: { destroy: reload },
                                taskDone: reload,
                            });
                        },
                    },
                    {
                        text: gettext('Add network UPS'),
                        iconCls: 'fa fa-fw fa-sitemap',
                        handler: function () {
                            Ext.create('PVE.node.UPSEdit', {
                                nodename: me.nodename,
                                autoShow: true,
                                listeners: { destroy: reload },
                            });
                        },
                    },
                    {
                        text: gettext('Edit'),
                        itemId: 'editButton',
                        iconCls: 'fa fa-fw fa-pencil',
                        disabled: true,
                        handler: edit,
                    },
                    {
                        text: gettext('Remove'),
                        itemId: 'removeButton',
                        iconCls: 'fa fa-fw fa-trash-o',
                        disabled: true,
                        handler: remove,
                    },
                    '->',
                    {
                        text: gettext('Reload'),
                        iconCls: 'fa fa-fw fa-refresh',
                        handler: reload,
                    },
                ],
                columns: [
                    { header: 'ID', dataIndex: 'ups', width: 110, renderer: text },
                    { header: gettext('NUT server'), dataIndex: 'host', width: 150, renderer: text },
                    { header: gettext('Port'), dataIndex: 'port', width: 65 },
                    { header: gettext('Name on the server'), dataIndex: 'upsname', width: 140, renderer: text },
                    {
                        header: gettext('Powered nodes'),
                        dataIndex: 'nodes',
                        width: 150,
                        renderer: (value) => text(value ? value.split(',').join(', ') : '-'),
                    },
                    {
                        header: gettext('Enabled'),
                        dataIndex: 'disable',
                        width: 75,
                        renderer: (value) => (value ? gettext('No') : gettext('Yes')),
                    },
                    { header: gettext('Comment'), dataIndex: 'comment', flex: 1, renderer: text },
                ],
                listeners: {
                    selectionchange: function (model, records) {
                        me.down('#editButton').setDisabled(!records.length);
                        me.down('#removeButton').setDisabled(!records.length);
                    },
                    itemdblclick: edit,
                },
            },
        ];
        // a plain docked component, because toolbar text does not wrap
        me.dockedItems = [
            {
                xtype: 'component',
                dock: 'bottom',
                padding: 8,
                userCls: 'pmx-hint',
                html: Ext.htmlEncode(
                    gettext(
                        "'Add USB UPS' sets up a UPS that is plugged into a node. 'Add network UPS' is for one that a NUT server already serves, such as a UPS with a network card.",
                    ),
                ),
            },
        ];

        me.callParent();
        reload();
    },
});

Ext.define('PVE.node.UPSEvents', {
    extend: 'Ext.grid.Panel',
    alias: 'widget.pveNodeUPSEvents',

    title: gettext('Events'),
    emptyText: gettext('No events recorded yet.'),
    // grows with the rows, then scrolls
    maxHeight: 300,
    disableSelection: true,
    // reloads with every status refresh: no "Loading..." mask each time
    viewConfig: { enableTextSelection: true, loadMask: false },

    statics: {
        severityIcons: {
            info: 'fa fa-fw fa-info-circle',
            warning: 'fa fa-fw fa-exclamation-triangle warning',
            error: 'fa fa-fw fa-times-circle critical',
        },
    },

    eventsUrl: function (ups) {
        return (
            '/api2/json/nodes/' +
            this.nodename +
            '/ups/events?ups=' +
            encodeURIComponent(ups) +
            '&limit=200'
        );
    },

    setUPS: function (ups) {
        let me = this;
        if (me.ups === ups) {
            return;
        }
        me.ups = ups;
        me.getStore().getProxy().setUrl(me.eventsUrl(ups));
        me.getStore().removeAll();
        me.reload();
    },

    reload: function () {
        let me = this;
        if (me.ups && !me.getStore().isLoading()) {
            me.getStore().load();
        }
    },

    initComponent: function () {
        let me = this;

        Ext.apply(me, {
            store: {
                model: 'pve-ups-event',
                sorters: [{ property: 'time', direction: 'DESC' }],
                proxy: { type: 'proxmox', url: me.eventsUrl(me.ups || '') },
            },
            columns: [
                {
                    header: gettext('Time'),
                    dataIndex: 'time',
                    width: 160,
                    renderer: (value) => Ext.Date.format(value, 'Y-m-d H:i:s'),
                },
                {
                    header: gettext('Severity'),
                    dataIndex: 'severity',
                    width: 100,
                    renderer: function (value) {
                        let icon = PVE.node.UPSEvents.severityIcons[value] || '';
                        return '<i class="' + icon + '"></i> ' + Ext.htmlEncode(value || '');
                    },
                },
                {
                    header: gettext('Event'),
                    dataIndex: 'message',
                    flex: 1,
                    renderer: function (value, meta, rec) {
                        let text = Ext.htmlEncode(value || rec.get('event'));
                        let details = rec.get('details');
                        if (details) {
                            text += ': ' + Ext.htmlEncode(details);
                        }
                        return text;
                    },
                },
                {
                    header: gettext('Status'),
                    dataIndex: 'status',
                    width: 110,
                    renderer: Ext.htmlEncode,
                },
                {
                    header: gettext('Charge'),
                    dataIndex: 'charge',
                    width: 80,
                    renderer: (value) => (Ext.isNumeric(value) ? value + ' %' : ''),
                },
                {
                    header: gettext('Runtime'),
                    dataIndex: 'runtime',
                    width: 80,
                    renderer: (value) => (Ext.isNumeric(value) ? Math.round(value / 60) + ' min' : ''),
                },
                {
                    header: gettext('Input'),
                    dataIndex: 'input_voltage',
                    width: 80,
                    renderer: (value) => (Ext.isNumeric(value) ? value + ' V' : ''),
                },
            ],
        });

        me.callParent();

        if (me.ups) {
            me.reload();
        }
    },
});

Ext.define('PVE.node.UPS', {
    extend: 'Ext.panel.Panel',
    alias: 'widget.pveNodeUPS',

    scrollable: true,
    bodyPadding: 5,

    charts: [
        { title: gettext('Battery charge'), field: 'charge', unit: 'percent' },
        { title: gettext('Runtime left'), field: 'runtime', axis: gettext('Minutes') },
        { title: gettext('Load'), field: 'load', unit: 'percent' },
        { title: gettext('Power'), field: 'power', axis: gettext('Watt') },
        { title: gettext('Input voltage'), field: 'input_voltage', axis: gettext('Volt') },
        { title: gettext('Battery voltage'), field: 'battery_voltage', axis: gettext('Volt') },
    ],

    rrdUrl: function (ups) {
        return (
            '/api2/json/nodes/' + this.nodename + '/ups/dev/' + encodeURIComponent(ups) + '/rrddata'
        );
    },

    // how long the status may go without a successful refresh before the
    // panel says so; also the timeout of each status request
    refreshTimeout: 10000,

    showMessage: function (html) {
        let me = this;
        me.down('#refreshError').setVisible(false);
        me.down('#message').update(html);
        me.down('#message').setVisible(true);
        me.down('#content').setVisible(false);
    },

    // A failed refresh keeps the last data on screen. Only once nothing has
    // refreshed for refreshTimeout does a line above the data say so; with
    // no data shown yet, the error replaces the panel content.
    onRefreshFailed: function (msg) {
        let me = this;
        let text = gettext('Error') + ': ' + Ext.htmlEncode(msg || gettext('unknown'));
        if (!me.lastRefresh || !me.down('#content').isVisible()) {
            me.showMessage(text);
            return;
        }
        if (Date.now() - me.lastRefresh < me.refreshTimeout) {
            return;
        }
        me.down('#refreshError').update(
            '<i class="fa fa-fw fa-exclamation-triangle warning"></i> ' +
                gettext('Could not refresh the UPS status, showing the last data') +
                ' (' + Ext.Date.format(new Date(me.lastRefresh), 'H:i:s') + '). ' +
                text,
        );
        me.down('#refreshError').setVisible(true);
    },

    // builds the status panel and charts once the first UPS is known
    buildContent: function (ups) {
        let me = this;

        me.rrdstore = Ext.create('Proxmox.data.RRDStore', {
            rrdurl: me.rrdUrl(ups),
            model: 'pve-ups-rrd',
        });

        let items = [
            { xtype: 'pveNodeUPSStatus', itemId: 'status', minHeight: 0 },
            {
                xtype: 'pveNodeUPSEvents',
                itemId: 'events',
                minHeight: 0,
                nodename: me.nodename,
                ups: ups,
            },
        ];
        me.charts.forEach(function (def) {
            items.push({
                xtype: 'proxmoxRRDChart',
                title: def.title,
                fields: [def.field],
                fieldTitles: [def.axis || def.title],
                unit: def.unit,
                store: me.rrdstore,
            });
        });

        let content = me.down('#content');
        content.add(items);
        me.contentBuilt = true;
        me.updateColumns();
        me.rrdstore.startUpdate();
    },

    selectUPS: function (ups) {
        let me = this;
        if (me.selectedUPS === ups) {
            return;
        }
        me.selectedUPS = ups;
        if (me.rrdstore) {
            me.rrdstore.rrdurl = me.rrdUrl(ups);
            me.rrdstore.setRRDUrl();
            me.rrdstore.load();
        }
        if (me.down('#events')) {
            me.down('#events').setUPS(ups);
        }
        me.refreshStatus();
    },

    refreshStatus: function () {
        let me = this;
        let store = me.upsStore;

        if (store.getCount() === 0) {
            me.down('#testButton').setDisabled(true);
            me.showMessage(
                gettext('No UPS is configured.') +
                    '<br><br>' +
                    Ext.htmlEncode(
                        "Use 'Manage UPS' to add one.",
                    ),
            );
            return;
        }

        let rec = store.getById(me.selectedUPS) || store.getAt(0);
        let ups = rec.get('ups');

        let selector = me.down('#selector');
        let names = store.getRange().map((r) => ({ ups: r.get('ups') }));
        if (Ext.encode(names) !== me.lastNames) {
            me.lastNames = Ext.encode(names);
            selector.getStore().loadData(names);
            selector.setVisible(names.length > 1);
        }

        if (!me.contentBuilt) {
            me.selectedUPS = ups;
            me.buildContent(ups);
        } else if (me.selectedUPS !== ups) {
            // the selected UPS was removed from the config
            me.selectUPS(ups);
            return;
        }
        selector.suspendEvent('change');
        selector.setValue(ups);
        selector.resumeEvent('change');

        me.down('#testButton').setDisabled(!me.canModify);

        me.down('#message').setVisible(false);
        me.down('#content').setVisible(true);
        me.down('#status').updateStatus(rec.data);
        me.down('#events').reload();
    },

    updateColumns: function () {
        let me = this;
        let content = me.down('#content');
        if (!content || !me.contentBuilt) {
            return;
        }
        let columnWidth = me.getWidth() >= 1400 ? 0.5 : 1;
        content.items.each(function (item) {
            item.columnWidth = item.itemId === 'status' || item.itemId === 'events' ? 1 : columnWidth;
        });
        content.updateLayout();
    },

    initComponent: function () {
        let me = this;

        me.nodename = me.pveSelNode.data.node;
        if (!me.nodename) {
            throw 'no node name specified';
        }

        let caps = Ext.state.Manager.get('GuiCap');
        let canModify = !!(caps && caps.nodes && caps.nodes['Sys.Modify']);
        me.canModify = canModify;

        me.upsStore = Ext.create('Proxmox.data.UpdateStore', {
            storeid: 'pve-ups-' + me.nodename,
            interval: 10000,
            model: 'pve-ups-status',
            proxy: {
                type: 'proxmox',
                url: '/api2/json/nodes/' + me.nodename + '/ups',
                timeout: me.refreshTimeout,
            },
        });

        Ext.apply(me, {
            tbar: [
                {
                    xtype: 'combobox',
                    itemId: 'selector',
                    fieldLabel: gettext('UPS'),
                    labelWidth: 40,
                    hidden: true,
                    editable: false,
                    queryMode: 'local',
                    store: { fields: ['ups'] },
                    displayField: 'ups',
                    valueField: 'ups',
                    listeners: {
                        change: function (field, value) {
                            if (value) {
                                me.selectUPS(value);
                            }
                        },
                    },
                },
                {
                    text: gettext('Settings'),
                    iconCls: 'fa fa-fw fa-gear',
                    disabled: !canModify,
                    handler: function () {
                        Ext.create('PVE.node.UPSSettings', {
                            nodename: me.nodename,
                            autoShow: true,
                            listeners: { destroy: () => me.upsStore.load() },
                        });
                    },
                },
                {
                    text: gettext('Manage UPS'),
                    iconCls: 'fa fa-fw fa-list',
                    disabled: !canModify,
                    handler: function () {
                        Ext.create('PVE.node.UPSManage', {
                            nodename: me.nodename,
                            autoShow: true,
                            listeners: { destroy: () => me.upsStore.load() },
                        });
                    },
                },
                {
                    text: gettext('Test notification'),
                    itemId: 'testButton',
                    iconCls: 'fa fa-fw fa-bell-o',
                    disabled: true,
                    handler: function () {
                        Ext.Msg.confirm(
                            gettext('Confirm'),
                            gettext('Send a test notification to the configured targets?'),
                            function (answer) {
                                if (answer !== 'yes') {
                                    return;
                                }
                                Proxmox.Utils.API2Request({
                                    url: '/nodes/' + me.nodename + '/ups/test-notify',
                                    method: 'POST',
                                    params: { ups: me.selectedUPS },
                                    waitMsgTarget: me,
                                    success: () =>
                                        Ext.Msg.alert(
                                            gettext('Test notification'),
                                            gettext('The test notification was handed to the notification system.'),
                                        ),
                                    failure: (response) =>
                                        Ext.Msg.alert(gettext('Error'), response.htmlStatus),
                                });
                            },
                        );
                    },
                },
                '->',
                { xtype: 'proxmoxRRDTypeSelector' },
            ],
            items: [
                {
                    xtype: 'component',
                    itemId: 'message',
                    padding: 20,
                    hidden: true,
                },
                {
                    xtype: 'component',
                    itemId: 'refreshError',
                    padding: '5 10',
                    hidden: true,
                },
                {
                    xtype: 'container',
                    itemId: 'content',
                    layout: 'column',
                    minWidth: 700,
                    hidden: true,
                    defaults: {
                        minHeight: 320,
                        padding: 5,
                        columnWidth: 1,
                    },
                },
            ],
            listeners: {
                activate: function () {
                    me.upsStore.startUpdate();
                    if (me.rrdstore) {
                        me.rrdstore.startUpdate();
                    }
                },
                deactivate: function () {
                    me.upsStore.stopUpdate();
                    if (me.rrdstore) {
                        me.rrdstore.stopUpdate();
                    }
                },
                destroy: function () {
                    me.upsStore.stopUpdate();
                    if (me.rrdstore) {
                        me.rrdstore.stopUpdate();
                    }
                },
                resize: function () {
                    me.updateColumns();
                },
            },
        });

        me.callParent();

        me.mon(me.upsStore, 'load', function (store, records, success, operation) {
            if (!success) {
                let msg = operation?.getError?.();
                if (msg && msg.statusText) {
                    msg = msg.statusText;
                }
                me.onRefreshFailed(msg);
                return;
            }
            me.lastRefresh = Date.now();
            me.down('#refreshError').setVisible(false);
            me.refreshStatus();
        });
    },
});

// Add the panel to the node view, right below "Summary" and "Notes".
// Proxmox has no plugin hook for this, so extend the generic config panel
// and act only when it is the node panel.
Ext.define('PVE.ups.NodeConfigOverride', {
    override: 'PVE.panel.Config',

    initComponent: function () {
        let me = this;

        // never let a problem here break the node view itself
        try {
            if (me.$className === 'PVE.node.Config' && Ext.isArray(me.items)) {
                let caps = Ext.state.Manager.get('GuiCap');
                if (caps && caps.nodes && caps.nodes['Sys.Audit']) {
                    let index = me.items.findIndex((item) => item.itemId === 'notes');
                    if (index < 0) {
                        index = me.items.findIndex((item) => item.itemId === 'summary');
                    }
                    me.items.splice(index + 1, 0, {
                        xtype: 'pveNodeUPS',
                        title: 'UPS',
                        iconCls: 'fa fa-battery-full',
                        itemId: 'ups',
                    });
                }
            }
        } catch (err) {
            console.error('pve-ups: could not add the UPS panel', err);
        }

        me.callParent(arguments);
    },
});
