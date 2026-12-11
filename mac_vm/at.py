#!/usr/bin/env python3
"""Send AT commands to the Quectel module and print the replies.

Runs inside the dev VM; from the Mac use mac_vm/at.sh, which pipes this script over SSH.
    mac_vm/at.sh 'AT+CPIN?' 'AT+CSIM=14,"00A40004023F00"'
    AT_PORT=/dev/quectel-at2 mac_vm/at.sh ATI     (another port)
Exits non-zero if any command returns ERROR or times out.
"""
import os
import sys
import time

import serial

# Interface 2 is the AT port on every UIS8910/8915 module; quectel-at2 (interface 8) is only
# verified on the EG912U.
PORT = os.environ.get("AT_PORT", "/dev/quectel-at")


def send(ser, cmd, timeout=5.0):
    ser.reset_input_buffer()
    ser.write((cmd + "\r").encode())
    out, end = b"", time.time() + timeout
    while time.time() < end:
        out += ser.read(1024)
        text = out.decode(errors="replace").rstrip()
        if text.endswith("OK") or text.endswith("ERROR") or "+CME ERROR" in text or "+CMS ERROR" in text:
            return text.strip(), "ERROR" not in text
    return out.decode(errors="replace").strip() or "<timeout>", False


def main(cmds):
    ok_all = True
    with serial.Serial(PORT, 115200, timeout=0.1) as ser:
        send(ser, "ATE0", 2)
        time.sleep(0.3)  # let any late echo/URC arrive so it isn't taken as the next reply
        ser.reset_input_buffer()
        for cmd in cmds or ["ATI"]:
            reply, ok = send(ser, cmd)
            ok_all &= ok
            print(f">>> {cmd}\n{reply}\n")
    return 0 if ok_all else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
