#!/usr/bin/env bash
# Run on the Fedora host. Creates the Windows VM with KVM/libvirt.
set -euo pipefail

# ---- EDIT THESE (or override as environment variables) ----
VM_NAME="${VM_NAME:-win-jenkins}"
ISO="${ISO:-/var/lib/libvirt/images/Win11.iso}"
OS_VARIANT="${OS_VARIANT:-win11}"      # e.g. win2k22 for Windows Server 2022
RAM_MB="${RAM_MB:-8192}"
VCPUS="${VCPUS:-4}"
DISK_GB="${DISK_GB:-120}"
# ------------------------------------------------------------

sudo dnf install -y @virtualization
# Fedora runs libvirt as separate services (virtqemud and others); the older libvirtd
# conflicts with them, so start it only where those are not in use.
if systemctl is-enabled -q virtqemud.socket 2>/dev/null; then
  sudo systemctl start virtqemud.socket virtnetworkd.socket
else
  sudo systemctl enable --now libvirtd
fi

if ! sudo test -f "$ISO"; then
  echo "Windows ISO not found: $ISO" >&2
  exit 1
fi

if ! sudo virsh net-info default | grep -q '^Active:.*yes'; then
  sudo virsh net-start default
fi
sudo virsh net-autostart default

sudo virt-install \
  --connect qemu:///system \
  --name "$VM_NAME" \
  --osinfo "$OS_VARIANT" \
  --memory "$RAM_MB" \
  --vcpus "$VCPUS" \
  --disk "size=$DISK_GB" \
  --cdrom "$ISO" \
  --network network=default \
  --graphics spice \
  --boot uefi \
  --tpm emulator \
  --noautoconsole

sudo virsh autostart "$VM_NAME"

echo "VM started. Press a key in its window when asked to boot from CD."
virt-manager --connect qemu:///system --show-domain-console "$VM_NAME"
