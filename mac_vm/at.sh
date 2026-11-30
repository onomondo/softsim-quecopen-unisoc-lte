#!/bin/sh
# Send AT commands to the module from the Mac, through the dev VM.
#   mac_vm/at.sh 'AT+QGMR' 'AT+CPIN?' 'AT+CSIM=14,"00A40004023F00"'
V="$(cd "$(dirname "$0")" && pwd)"
args=""
for a in "$@"; do
    args="$args '$(printf '%s' "$a" | sed "s/'/'\\\\''/g")'"
done
"$V/ssh.sh" "python3 - $args" < "$V/at.py"
