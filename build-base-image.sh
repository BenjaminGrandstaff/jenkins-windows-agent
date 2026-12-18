#!/usr/bin/env bash
# Builds the Windows 11 base image that every build VM starts from. Run once, on the
# Fedora host, from your normal account (it uses sudo):
#
#   ./build-base-image.sh ~/Downloads/Win11_Enterprise_Eval.iso
#
# Unattended; takes about an hour. To watch:
#   virt-manager --connect qemu:///system --show-domain-console win-jenkins-base
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

iso=${1:?Usage: ./build-base-image.sh PATH/TO/WINDOWS_11.iso}
IMAGE_DIR=${IMAGE_DIR:-/var/lib/libvirt/images/win-jenkins}
DISK_GB=${DISK_GB:-80}            # thin: uses about 35 GB
RAM_MB=${RAM_MB:-8192}
VCPUS=${VCPUS:-4}
TIMEOUT_MIN=${TIMEOUT_MIN:-240}

name=win-jenkins-base
base=$IMAGE_DIR/base.qcow2
virsh() { sudo virsh -c qemu:///system -q "$@"; }

[ -f "$iso" ] || { echo "$iso not found" >&2; exit 1; }
if sudo test -e "$base"; then
  echo "$base already exists. To build a new one, stop the scaler and delete it first:" >&2
  echo "  sudo systemctl stop win-agent-scaler && sudo rm $base" >&2
  exit 1
fi
if virsh dominfo "$name" >/dev/null 2>&1; then
  echo "A VM named $name is left from an earlier attempt. Remove it with:" >&2
  echo "  sudo virsh -c qemu:///system destroy $name; sudo virsh -c qemu:///system undefine $name --nvram" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Password of the "builder" account, for logging in at the VM's console if needed
password=$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20)
install -d -m 700 ~/.config/jenkins-windows-agent
(umask 077; printf '%s\n' "$password" > ~/.config/jenkins-windows-agent/builder-password)

mkdir "$work/cd"
sed "s/@@PASSWORD@@/$password/g" "$here/image/autounattend.xml" > "$work/cd/autounattend.xml"
cp "$here/image/provision.ps1" "$here/image/agent-boot.ps1" "$work/cd/"
xorriso -as mkisofs -quiet -J -R -V UNATTEND -o "$work/unattend.iso" "$work/cd"

sudo install -d -m 755 "$IMAGE_DIR" "$IMAGE_DIR/clones"
sudo install -m 644 "$work/unattend.iso" "$IMAGE_DIR/unattend.iso"
echo "Copying the ISO to $IMAGE_DIR, where the VM can read it ..."
sudo install -m 644 "$iso" "$IMAGE_DIR/windows.iso"

echo "Starting the install ..."
sudo virt-install --connect qemu:///system --name "$name" --osinfo win11 \
  --memory "$RAM_MB" --vcpus "$VCPUS" --cpu host-passthrough \
  --boot firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes \
  --tpm emulator \
  --disk path="$base",size="$DISK_GB",format=qcow2,bus=sata \
  --cdrom "$IMAGE_DIR/windows.iso" \
  --disk path="$IMAGE_DIR/unattend.iso",device=cdrom,bus=sata \
  --network network=default,model=e1000e \
  --graphics spice --noautoconsole --wait -1 >"$work/virt-install.log" 2>&1 &
installer=$!

# The Windows ISO waits for a key press before it boots
for _ in $(seq 40); do
  sleep 1
  virsh send-key "$name" KEY_ENTER >/dev/null 2>&1 || true
done

echo "Installing Windows, the build tools and the Jenkins agent. This takes about an hour."
deadline=$((SECONDS + TIMEOUT_MIN * 60))
if ! wait "$installer"; then
  cat "$work/virt-install.log" >&2
  exit 1
fi
# virt-install returns after Windows' first restart; provision.ps1 shuts the VM down when done
while [ "$(virsh domstate "$name" 2>/dev/null)" != "shut off" ]; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "Not finished after $TIMEOUT_MIN minutes. Look at the VM's screen; C:\\provision.log has the details:" >&2
    echo "  virt-manager --connect qemu:///system --show-domain-console $name" >&2
    exit 1
  fi
  sleep 30
done

virsh undefine "$name" --nvram >/dev/null       # keeps the disk; removes the TPM state
sudo rm -f "$IMAGE_DIR/windows.iso" "$IMAGE_DIR/unattend.iso"
sudo chmod 444 "$base"
echo "Base image ready: $base ($(sudo du -h "$base" | cut -f1) used)"
