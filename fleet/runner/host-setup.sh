#!/bin/bash
# Makes a Linux machine (Ubuntu 24.04) a host of the fleet pool (pronto-plugins fleet/README.md), once, as an
# account with sudo. bin/pronto-fleet host <ssh target> runs it there with fleet.cue's snapshot and this Mac's key:
#
#   sudo bash host-setup.sh <apt snapshot id> "<ssh public key of the machine running launch@fleet>"
#
# It installs rootless podman from that dated snapshot of Ubuntu's archive and makes the account pronto-tools: no
# password, no sudo, in no group but its own, a home of mode 700, lingering so its containers outlive a login. The
# controller reaches it by ssh with that one key; the account holds no GitHub credential.
set -euo pipefail
snapshot=${1:?usage: host-setup.sh <apt snapshot id> <ssh public key of the controller>}
key=${2:?usage: host-setup.sh <apt snapshot id> <ssh public key of the controller>}
user=pronto-tools

apt-get update -qq --snapshot "$snapshot"
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --snapshot "$snapshot" podman uidmap passt fuse-overlayfs >/dev/null
id "$user" >/dev/null 2>&1 || useradd -m -s /bin/bash -U "$user"
for g in sudo docker adm lxd; do gpasswd -d "$user" "$g" >/dev/null 2>&1 || true; done
passwd -l "$user" >/dev/null
home=$(getent passwd "$user" | cut -d: -f6)
chmod 700 "$home"
grep -q "^$user:" /etc/subuid || usermod --add-subuids 200000-265535 --add-subgids 200000-265535 "$user"
install -d -m 700 -o "$user" -g "$user" "$home/.ssh"
printf '%s\n' "$key" > "$home/.ssh/authorized_keys"
chown "$user:$user" "$home/.ssh/authorized_keys"; chmod 600 "$home/.ssh/authorized_keys"
loginctl enable-linger "$user"
echo "fleet host ready: $(hostname) $(uname -m), $(nproc) cores, $(free -g | awk '/Mem:/{print $2}') GiB"
