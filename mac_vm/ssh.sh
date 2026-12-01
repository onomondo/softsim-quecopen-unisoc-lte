#!/bin/sh
# SSH into the dev VM (or run a command in it): mac_vm/ssh.sh [ssh args] [command]
ST="$(cd "$(dirname "$0")" && pwd)/.state"
exec ssh -q -i "$ST/id_ed25519" -p 2222 \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    dev@127.0.0.1 "$@"
