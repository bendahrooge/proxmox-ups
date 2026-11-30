#!/usr/bin/env bash
# Installs pve-ups on this Proxmox VE node: adds the signed apt repository
# and installs the package. Safe to run again; it then just upgrades.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/bendahrooge/proxmox-ups/main/install.sh)"
#
# Run it on every node in the cluster.
set -euo pipefail

REPO_URL=https://bendahrooge.github.io/proxmox-ups
SUITE=trixie
KEYRING=/usr/share/keyrings/pve-ups.gpg
SOURCES=/etc/apt/sources.list.d/pve-ups.sources

if [ -t 1 ]; then
    bold=$'\e[1m' green=$'\e[32m' red=$'\e[31m' reset=$'\e[0m'
else
    bold='' green='' red='' reset=''
fi
info() { printf '%s==>%s %s\n' "$green$bold" "$reset" "$*"; }
die()  { printf '%serror:%s %s\n' "$red$bold" "$reset" "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run this as root"
command -v pveversion >/dev/null 2>&1 || die "this is not a Proxmox VE node (pveversion not found)"

. /etc/os-release
[ "${VERSION_CODENAME:-}" = "$SUITE" ] \
    || die "pve-ups needs Proxmox VE 9 (Debian $SUITE); this node runs Debian ${VERSION_CODENAME:-unknown}"

command -v curl >/dev/null 2>&1 || { info "Installing curl"; apt-get update -q || true; apt-get install -y -q curl ca-certificates; }

info "Adding the pve-ups signing key"
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
curl -fsSL "$REPO_URL/pve-ups.gpg" -o "$tmp" || die "could not download $REPO_URL/pve-ups.gpg"
[ -s "$tmp" ] || die "the downloaded signing key is empty"
install -m 0644 "$tmp" "$KEYRING"

info "Adding the pve-ups apt repository"
cat > "$SOURCES" <<EOF
Types: deb
URIs: $REPO_URL
Suites: $SUITE
Components: main
Signed-By: $KEYRING
EOF

info "Updating package lists"
# A node without a subscription that still lists the enterprise repositories
# fails a full update (401). Then refresh only the pve-ups repository, so the
# install does not depend on fixing that first.
if ! apt-get update -q; then
    printf '%swarning:%s apt-get update reported errors (often the enterprise repository on a node without a subscription); refreshing only the pve-ups repository\n' "$red$bold" "$reset" >&2
    apt-get update -q -o Dir::Etc::sourcelist="$SOURCES" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 \
        || die "could not read the pve-ups repository at $REPO_URL"
fi

info "Installing pve-ups"
DEBIAN_FRONTEND=noninteractive apt-get install -y pve-ups

info "Done: pve-ups $(dpkg-query -W -f='${Version}' pve-ups) is installed on $(hostname)."
echo "Install it on every other node in the cluster too, then open a node in the"
echo "web interface and go to UPS -> Manage UPS to add your UPS."
echo "(Reload the browser tab if the UPS tab does not show up.)"
