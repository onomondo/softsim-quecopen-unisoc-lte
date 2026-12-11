#!/bin/sh
# Boot the dev VM headless in the background, with the Quectel module's USB passed through.
# Both the normal-mode device (2c7c:0901) and the UIS8910/8915 download-mode device
# (0525:a4a7, used while flashing) are attached automatically whenever they appear on the Mac.
#
#   mac_vm/start.sh          normal use (AT commands, APDUs)
#   mac_vm/start.sh --sudo   needed for flashing: runs QEMU as root (asks for your password)
#
# Works for any UIS8910/8915 module (EC200U, EC600U, EG912U, EG915U, ...): they all enumerate
# as 2c7c:0901. With several modules on the Mac, pin the VM to one by its USB port instead:
#   MODULE_USB=<bus>:<port> mac_vm/start.sh     e.g. MODULE_USB=0:1.2
# (bus and port as QEMU's monitor lists them: echo 'info usbhost' | nc 127.0.0.1 4444).
# The module stays on the same port in download mode, so flashing keeps working.
#
# Why --sudo: in download mode the module is a CDC-ACM device, which macOS grabs with its own
# driver (/dev/cu.usbmodem*). Only a root QEMU may detach that driver; otherwise the VM sees the
# device but can't configure it, and QDloader loops on "USBDEVFS_CLAIMINTERFACE ... errno: 2".
set -eu
SUDO=""
[ "${1:-}" = "--sudo" ] && SUDO=sudo

V="$(cd "$(dirname "$0")" && pwd)"
ST="$V/.state"
QEMU_SHARE="$(brew --prefix qemu 2>/dev/null)/share/qemu"

[ -f "$ST/disk.qcow2" ] || { echo "Run $V/setup.sh first" >&2; exit 1; }
if [ -f "$ST/qemu.pid" ] && ps -p "$(cat "$ST/qemu.pid")" >/dev/null 2>&1; then
    echo "VM already running as $(ps -o user= -p "$(cat "$ST/qemu.pid")") (pid $(cat "$ST/qemu.pid"))"; exit 0
fi
[ -n "$SUDO" ] && sudo -v   # ask for the password now, in the foreground

# USB passthrough: by vendor/product ID (first matching module), or by host port (MODULE_USB)
if [ -n "${MODULE_USB:-}" ]; then
    case "$MODULE_USB" in
        *:*) ;;
        *) echo "MODULE_USB must be <bus>:<port>, e.g. 0:1.2" >&2; exit 1 ;;
    esac
    USB_DEVS="-device usb-host,bus=xhci.0,hostbus=${MODULE_USB%%:*},hostport=${MODULE_USB#*:},id=module"
else
    USB_DEVS="-device usb-host,bus=xhci.0,vendorid=0x2c7c,productid=0x0901,id=quectel
              -device usb-host,bus=xhci.0,vendorid=0x0525,productid=0xa4a7,id=unisoc_dl"
fi

# QEMU's own -daemonize crashes on macOS (fork after Objective-C init), so detach with nohup.
nohup $SUDO qemu-system-aarch64 \
  -name evb-vm \
  -machine virt -accel hvf -cpu host -smp 2 -m 1024 \
  -drive if=pflash,format=raw,readonly=on,file="$QEMU_SHARE/edk2-aarch64-code.fd" \
  -drive if=pflash,format=raw,file="$ST/efivars.fd" \
  -drive if=virtio,format=qcow2,file="$ST/disk.qcow2" \
  -drive if=virtio,format=raw,readonly=on,file="$ST/seed.iso" \
  -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-pci,netdev=net0 \
  -device qemu-xhci,id=xhci \
  $USB_DEVS \
  -monitor tcp:127.0.0.1:4444,server,nowait \
  -serial file:"$ST/console.log" \
  -display none \
  -pidfile "$ST/qemu.pid" >>"$ST/qemu.log" 2>&1 &
sleep 2
[ -f "$ST/qemu.pid" ] && $SUDO chmod 644 "$ST/qemu.pid"
[ -f "$ST/qemu.pid" ] && ps -p "$(cat "$ST/qemu.pid")" >/dev/null 2>&1 || {
    echo "QEMU failed to start, see $ST/qemu.log" >&2; exit 1; }

printf 'Waiting for SSH'
i=0
until "$V/ssh.sh" -o ConnectTimeout=3 true 2>/dev/null; do
    i=$((i + 1)); [ $i -gt 60 ] && { echo " timed out, see $ST/console.log" >&2; exit 1; }
    printf '.'; sleep 3
done
echo " ready"
"$V/ssh.sh" 'cloud-init status --wait >/dev/null 2>&1; lsusb | grep -iE "2c7c|0525" || echo "Module USB not attached (yet)"'
