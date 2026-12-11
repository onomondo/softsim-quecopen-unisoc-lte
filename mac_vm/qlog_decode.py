#!/usr/bin/env python3
"""Pull the SoftSIM-relevant lines out of a QLog AP log (.bin) from a UIS8910/8915 module.

    python3 qlog_decode.py 'Log(...).0000.bin' [--all]

Prints, in capture order:
  REQ / RSP   every APDU the modem sends to the SoftSIM and the reply (logged by the
              Quectel vSIM adapter as "VSIM APDU REQ/RSP: %*s")
  SS          the SoftSIM's own log lines (ss_logp -> "softsim:%s %d %s")
  ql_vsim     the port's own log lines (QL_VSIM_IMG_LOG)
With --all, any other record whose format string mentions sim/sms/stk/refresh too.

The AP log is Unisoc's binary trace: each record holds the printf format string
followed by its arguments. %*s args are <tag:1><ptr:4><len:2 LE><bytes>; the
softsim record is <func\\0><line:4 LE><text\\0>. Records are found by their
format strings, so unknown record types are just skipped.
"""
import re
import sys

APDU = re.compile(rb"VSIM APDU (REQ|RSP): %\*s\x00")
SS = re.compile(rb"softsim:%s %d %s\x00")
QLV = re.compile(rb"ql_vsim_img:%s %d ([^\x00]{1,200})\x00")
OTHER = re.compile(rb"([ -~]{0,120}(?:[Ss][Ii][Mm]|SMS|[Ss]ms|STK|[Ss]tk|SAT|REFRESH|[Rr]efresh|[Ee]nvelope)[ -~]{0,120})\x00")


def cstr(d, i):
    j = d.find(b"\x00", i)
    return d[i:j].decode(errors="replace"), j + 1


def main(path, show_all):
    with open(path, "rb") as f:
        d = f.read()
    events = []
    for m in APDU.finditer(d):
        i = m.end() + 5                      # skip tag + pointer
        n = int.from_bytes(d[i:i + 2], "little")
        data = d[i + 2:i + 2 + n]
        if 0 < n <= 300 and len(data) == n:
            events.append((m.start(), m.group(1).decode(), data.hex().upper()))
    for m in SS.finditer(d):
        _, i = cstr(d, m.end())              # function name (ss_logp)
        text, _ = cstr(d, i + 4)             # skip line number
        events.append((m.start(), "SS", text.rstrip()))
    for m in QLV.finditer(d):
        events.append((m.start(), "ql_vsim", m.group(1).decode(errors="replace")))
    if show_all:
        seen = {e[0] for e in events}
        for m in OTHER.finditer(d):
            if not any(abs(m.start() - s) < 8 for s in seen):
                events.append((m.start(), "fmt", m.group(1).decode(errors="replace")))
    for _, kind, text in sorted(events):
        print(f"{kind:7} {text}")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--all"]
    if len(args) != 1:
        sys.exit(__doc__)
    main(args[0], "--all" in sys.argv)
