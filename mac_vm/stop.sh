#!/bin/sh
# Shut the dev VM down cleanly (falls back to killing QEMU).
V="$(cd "$(dirname "$0")" && pwd)"
ST="$V/.state"

running() { [ -f "$ST/qemu.pid" ] && ps -p "$(cat "$ST/qemu.pid")" >/dev/null 2>&1; }

running || { rm -f "$ST/qemu.pid"; echo "VM not running"; exit 0; }
"$V/ssh.sh" -o ConnectTimeout=3 'sudo systemctl poweroff' 2>/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10; do
    running || { rm -f "$ST/qemu.pid"; echo "VM stopped"; exit 0; }
    sleep 2
done
PID="$(cat "$ST/qemu.pid")"
if [ "$(ps -o user= -p "$PID")" = root ]; then sudo kill "$PID"; else kill "$PID"; fi && rm -f "$ST/qemu.pid" && echo "VM killed"
