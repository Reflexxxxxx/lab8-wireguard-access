#!/usr/bin/env bash
# provision/node.sh <ip> <fqdn>
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
IP="${1:?ip required}"
FQDN="${2:?fqdn required}"
SHORT="${FQDN%%.*}"
apt-get update -qq
apt-get install -y -qq python3 sudo ca-certificates
id -u lab >/dev/null 2>&1 || useradd -m -s /bin/bash lab
install -d -m 700 -o lab -g lab /home/lab/.ssh
install -m 600 -o lab -g lab /tmp/lab8_ed25519.pub /home/lab/.ssh/authorized_keys
rm -f /tmp/lab8_ed25519.pub
echo 'lab ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-lab
chmod 440 /etc/sudoers.d/90-lab
hostnamectl set-hostname "$FQDN"
sed -i "/ $SHORT\(\.lab8\.local\)\?$/d" /etc/hosts
echo "$IP $FQDN $SHORT" >> /etc/hosts
timedatectl set-timezone Europe/Moscow
mkdir -p /etc/systemd/resolved.conf.d
cat > /etc/systemd/resolved.conf.d/10-lab8.conf <<'EOF2'
[Resolve]
DNS=192.168.0.1 1.1.1.1
EOF2
systemctl restart systemd-resolved
NAT_IFACE=$(ip -4 route show default | awk '{print $5; exit}')
HO_IFACE=$(ip -o link show | awk -F': ' '{print $2}' | awk '{print $1}' | grep -vx -e lo -e "$NAT_IFACE" | head -1)
echo "host-only: $HO_IFACE -> $IP/24 (nat: $NAT_IFACE)"
cat > /etc/netplan/60-lab8-hostonly.yaml <<EOF2
network:
  version: 2
  ethernets:
    $HO_IFACE:
      dhcp4: false
      dhcp6: false
      addresses: [$IP/24]
      optional: true
EOF2
chmod 600 /etc/netplan/60-lab8-hostonly.yaml
netplan apply
