#!/usr/bin/env bash
set -euo pipefail

sudo dnf clean all
sudo cloud-init clean --logs
sudo rm -f /home/*/.ssh/authorized_keys /root/.ssh/authorized_keys
sudo truncate -s 0 /etc/machine-id
sudo find /var/log -type f -exec truncate -s 0 {} \;
history -c || true
sudo rm -f /home/*/.bash_history /root/.bash_history