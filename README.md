# proxmox-ups

UPS monitoring for Proxmox VE. It uses [NUT](https://networkupstools.org/),
so it works with any UPS that NUT supports.

![The UPS panel in the node view of the Proxmox VE web interface](docs/ups-panel.png)

Demo URL: [https://ups-pve-demo.ben.technology](https://ups-pve-demo.ben.technology/#v1:0:=node%2Fups-demo:4:=ups::::::)

## Features

- A **UPS** tab on each node showing live status and history graphs
- An event list of what happened to each UPS (power loss, power back, low
  battery, low or high input voltage, overload, lost communication, shutdowns)
- Alerts through the Proxmox notification system (on battery, power back,
  low battery and more)
- Optional automatic shutdown of nodes when the battery runs low
- Several UPS devices, managed from the web interface

## Install

Run this as root on **every** node in the cluster (in the node's **Shell**
in the web interface, or over SSH):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/bendahrooge/proxmox-ups/main/install.sh)"
```

It adds the signed pve-ups apt repository and installs the package. Running
it again is safe. Needs Proxmox VE 9 (Debian 13 trixie).

### Manual install

The same steps by hand:

```bash
curl -fsSL https://bendahrooge.github.io/proxmox-ups/pve-ups.gpg -o /usr/share/keyrings/pve-ups.gpg
```

```bash
cat > /etc/apt/sources.list.d/pve-ups.sources <<'EOF'
Types: deb
URIs: https://bendahrooge.github.io/proxmox-ups
Suites: trixie
Components: main
Signed-By: /usr/share/keyrings/pve-ups.gpg
EOF
```

```bash
apt update && apt install pve-ups
```

Updates arrive with the normal `apt full-upgrade`.

## Set up a UPS

1. Plug the UPS into a node by USB.
2. In the web interface, open that node, then **UPS** → **Manage UPS** →
   **Add USB UPS**.
3. Pick the node and the device, give it a name, and choose which nodes it
   powers.

Every node in the cluster can now see the UPS. A UPS already served by a
NUT server (for example one with a network card) is added with
**Add network UPS** instead.

## Automatic shutdown

Open **UPS** → **Settings**. There are three modes:

- **Disabled** (default): nothing happens.
- **Dry run**: logs and notifies when it *would* shut down.
- **Enabled**: while the UPS is on battery, shuts down the nodes it powers
  once runtime or charge drops below your limit, the time on battery passes
  it, or the UPS reports a low battery.

Try dry run first.

## Command line

```bash
pve-ups status
```

```bash
pve-ups events
```

## Uninstall

On each node:

```bash
apt remove pve-ups
```

This removes the UPS tab and API from the web interface and restores the
Proxmox files pve-ups changed. Reload the browser tab afterwards.

It leaves these in place, so reinstalling picks up where you left off:

- `/etc/pve/ups.cfg`: the UPS list and settings, shared by the cluster
- `/var/lib/pve-ups`: the history graphs, the event list and a local copy of
  the settings
- `/etc/nut`: the NUT configuration, and the `.bak-*` copies made when a
  USB UPS was added. NUT itself stays installed and keeps serving the UPS.

To remove the settings and history too:

```bash
rm -rf /var/lib/pve-ups
```

```bash
rm -f /etc/pve/ups.cfg
```

The second command is needed only once per cluster. To stop NUT as well,
`apt remove nut-server nut-client`, or restore your own NUT files from the
`.bak-*` copies in `/etc/nut`.

## Development

```bash
make test
```

```bash
make deb
```

## License

AGPL-3.0, like Proxmox VE. See [LICENSE](LICENSE).
