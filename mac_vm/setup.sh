#!/bin/sh
# One-time setup of the Linux dev VM used to talk to a Quectel UIS8910/8915 module (EC200U,
# EC600U, EG912U, EG915U, ...) over its USB link.
# Creates everything under mac_vm/.state (git-ignored). Safe to re-run: existing files are kept.
set -eu

V="$(cd "$(dirname "$0")" && pwd)"
ST="$V/.state"
IMG_NAME=ubuntu-24.04-server-cloudimg-arm64.img
IMG_URL=https://cloud-images.ubuntu.com/releases/noble/release
QEMU_SHARE="$(brew --prefix qemu 2>/dev/null)/share/qemu"

command -v qemu-system-aarch64 >/dev/null || { echo "qemu missing: brew install qemu" >&2; exit 1; }
mkdir -p "$ST/img" "$ST/seed"

# 1. Ubuntu cloud image, verified against Canonical's SHA256SUMS
if [ ! -f "$ST/img/$IMG_NAME" ]; then
    echo "Downloading $IMG_NAME (~620 MB)"
    curl -fL -o "$ST/img/$IMG_NAME.part" "$IMG_URL/$IMG_NAME"
    curl -fsSL -o "$ST/img/SHA256SUMS" "$IMG_URL/SHA256SUMS"
    (cd "$ST/img" && grep " \*\{0,1\}$IMG_NAME\$" SHA256SUMS | sed "s/$IMG_NAME/$IMG_NAME.part/" | shasum -a 256 -c -)
    mv "$ST/img/$IMG_NAME.part" "$ST/img/$IMG_NAME"
fi

# 2. VM disk (copy-on-write overlay on the base image) and UEFI variable store
[ -f "$ST/disk.qcow2" ] || (cd "$ST" && qemu-img create -q -f qcow2 -F qcow2 -b "img/$IMG_NAME" disk.qcow2 20G)  # relative backing path survives moving the folder
[ -f "$ST/efivars.fd" ] || cp "$QEMU_SHARE/edk2-arm-vars.fd" "$ST/efivars.fd"

# 3. SSH key used only for this VM
[ -f "$ST/id_ed25519" ] || ssh-keygen -q -t ed25519 -N '' -C evb-vm -f "$ST/id_ed25519"

# 4. cloud-init seed: user, packages, USB serial driver and a stable AT port name
cat > "$ST/seed/meta-data" <<EOF
instance-id: evb-vm-1
local-hostname: evb-vm
EOF
cat > "$ST/seed/user-data" <<EOF
#cloud-config
users:
  - name: dev
    groups: [dialout, plugdev, sudo]
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $(cat "$ST/id_ed25519.pub")
package_update: true
packages: [python3-serial, usbutils, picocom, git, build-essential, libusb-1.0-0-dev, pkg-config]
write_files:
  - path: /etc/modules-load.d/option.conf
    content: "option\n"
  - path: /etc/udev/rules.d/99-quectel.rules
    content: |
      # UIS8910/8915 modules (EC200U, EG912U, EG915U, ...) in normal mode: bind the option serial driver
      ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="2c7c", ATTR{idProduct}=="0901", RUN+="/bin/sh -c 'echo 2c7c 0901 > /sys/bus/usb-serial/drivers/option1/new_id || true'"
      # AT ports: interface 2 -> /dev/quectel-at (all models), interface 8 -> /dev/quectel-at2 (verified on EG912U)
      SUBSYSTEM=="tty", ATTRS{idVendor}=="2c7c", ATTRS{idProduct}=="0901", ENV{ID_USB_INTERFACE_NUM}=="02", SYMLINK+="quectel-at", MODE="0666"
      SUBSYSTEM=="tty", ATTRS{idVendor}=="2c7c", ATTRS{idProduct}=="0901", ENV{ID_USB_INTERFACE_NUM}=="08", SYMLINK+="quectel-at2", MODE="0666"
      # UIS8910/8915 download (flashing) mode, used by QDloader via usbfs
      SUBSYSTEM=="usb", ATTR{idVendor}=="0525", ATTR{idProduct}=="a4a7", MODE="0666", ENV{ID_MM_DEVICE_IGNORE}="1"
  # Ubuntu's automatic updates can boot the VM into a new kernel whose linux-modules-extra
  # (which holds the option driver) isn't installed, and then no AT ports appear. Check every boot.
  - path: /usr/local/sbin/ensure-option-driver
    permissions: "0755"
    content: |
      #!/bin/sh
      set -eu
      if ! modinfo option >/dev/null 2>&1; then
          apt-get -o DPkg::Lock::Timeout=300 update -qq
          DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq "linux-modules-extra-\$(uname -r)"
      fi
      modprobe option
      udevadm trigger --action=add --subsystem-match=usb --attr-match=idVendor=2c7c
  - path: /etc/systemd/system/ensure-option-driver.service
    content: |
      [Unit]
      Description=Install the option USB-serial driver for the running kernel
      Wants=network-online.target
      After=network-online.target
      [Service]
      Type=oneshot
      ExecStart=/usr/local/sbin/ensure-option-driver
      [Install]
      WantedBy=multi-user.target
runcmd:
  # ModemManager probes and locks the module's ports, which breaks our own AT access
  - [systemctl, disable, --now, ModemManager]
  - [udevadm, control, --reload]
  - [systemctl, daemon-reload]
  - [systemctl, enable, --now, ensure-option-driver.service]
EOF
rm -f "$ST/seed.iso"
hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$ST/seed.iso" "$ST/seed"

echo "Setup done. Start the VM with: $V/start.sh"
