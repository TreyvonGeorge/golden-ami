#!/usr/bin/env bash
# Generalize the instance so every launch gets fresh identity, keys and logs.
set -euo pipefail

sudo dnf clean all
sudo rm -rf /var/cache/dnf/*

# cloud-init re-runs on first boot of each instance
sudo cloud-init clean --logs --seed

# SSH: no baked-in keys. Host keys are regenerated at first boot
# (cloud-init / sshd-keygen), authorized_keys come from the EC2 key pair.
sudo rm -f /etc/ssh/ssh_host_*
sudo rm -f /home/*/.ssh/authorized_keys /root/.ssh/authorized_keys

# Unique machine-id per instance (empty file => regenerated at boot)
sudo truncate -s 0 /etc/machine-id
sudo rm -f /var/lib/dbus/machine-id

# Logs: rotate + vacuum the journal properly instead of truncating binary files
sudo journalctl --rotate || true
sudo journalctl --vacuum-time=1s || true
sudo find /var/log -type f ! -path '/var/log/journal/*' -exec truncate -s 0 {} \;

# Build leftovers
sudo rm -rf /home/*/.ansible /root/.ansible /tmp/* /var/tmp/*
sudo rm -f /home/*/.bash_history /root/.bash_history

sync
