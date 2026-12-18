#!/usr/bin/env bash
# Installs or updates the service that starts and deletes the Windows build VMs.
# Keeps an existing /etc/win-agent-scaler.env.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

sudo install -d /opt/win-agent-scaler
sudo install -m 755 "$here/scaler/win-agent-scaler.py" /opt/win-agent-scaler/
sudo install -m 644 "$here/scaler/win-agent-scaler.service" /etc/systemd/system/
if ! sudo test -f /etc/win-agent-scaler.env; then
  sudo install -m 600 "$here/scaler/win-agent-scaler.env" /etc/win-agent-scaler.env
fi
sudo systemctl daemon-reload
sudo systemctl enable -q win-agent-scaler
sudo systemctl restart win-agent-scaler
echo "Installed. Follow it with: journalctl -u win-agent-scaler -f"
