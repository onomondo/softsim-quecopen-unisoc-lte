# Dev VM for the EG912U dev kit

A small headless Ubuntu VM (QEMU on macOS) that gets the EG912U module's USB device passed
through. Inside the VM, Linux's `option` driver exposes the module's USB serial ports, giving a
clean channel for AT commands and APDUs to the SoftSIM, without depending on the dev kit's COM1
RS-232 port.

It is also the same environment a Linux CI runner would use, so scripts written here should
carry over to hardware-in-the-loop tests later.

## Requirements

- Apple Silicon Mac with Homebrew and QEMU: `brew install qemu`
- The dev kit powered from its DC adapter, with the micro-USB cable in **JB01** (module USB)
  connected to the Mac

## Usage

```sh
mac_vm/setup.sh     # once: downloads Ubuntu 24.04 arm64 (~620 MB, checksum-verified), creates disk, SSH key, cloud-init seed
mac_vm/start.sh     # boot headless in the background; waits for SSH and prints whether the module is attached
mac_vm/at.sh 'AT+QGMR' 'AT+CPIN?' 'AT+QCCID'            # send AT commands from the Mac
mac_vm/at.sh 'AT+CSIM=14,"00A40004023F00"'              # send an APDU to the SoftSIM (SELECT MF)
mac_vm/ssh.sh       # shell in the VM (e.g. picocom -b 115200 /dev/quectel-at)
mac_vm/stop.sh      # shut the VM down
```

`at.sh` prints each command and reply, and exits non-zero if any command returns `ERROR` or times out.

All VM state (base image, disk, SSH key, logs) lives in `mac_vm/.state/`, which is git-ignored.
Delete `mac_vm/.state/disk.qcow2` and `mac_vm/.state/efivars.fd` and re-run `setup.sh` for a fresh VM
without downloading the image again.

## What's inside the VM

| Item | Details |
|---|---|
| OS | Ubuntu 24.04 arm64 cloud image, 2 vCPU, 1 GB RAM, hardware-accelerated (HVF) |
| Login | user `dev`, passwordless sudo, key in `mac_vm/.state/id_ed25519`, SSH on `127.0.0.1:2222` |
| USB passthrough | `2c7c:0901` (EG912U, normal mode) and `0525:a4a7` (UIS8910/8915 download mode, used while flashing), attached whenever they appear on the Mac |
| Serial driver | `option` (from `linux-modules-extra`), loaded at boot, bound to `2c7c:0901` |
| Stable port names | `/dev/quectel-at` (interface 2) and `/dev/quectel-at2` (interface 8): the two AT ports |
| Packages | `python3-serial`, `picocom`, `usbutils`, plus `git`, `build-essential`, `libusb-1.0-0-dev` for building flashing tools |
| ModemManager | disabled: it probes and locks the module's ports and wedged the USB passthrough |
| QEMU monitor | `nc 127.0.0.1 4444` (e.g. `info usb`, `info usbhost`) |

The module exposes 7 USB serial ports (`/dev/ttyUSB0`–`6`): interfaces 2 and 8 answer AT
commands; interfaces 5 and 6 (`ttyUSB3`, `ttyUSB4`) carry binary diag/trace data.

## Troubleshooting

- **`Module USB not attached`**: check `ioreg -p IOUSB | grep Android` on the Mac. The module's
  USB tends to drop out when the VM stops. Reboot the module so it re-enumerates: send
  `AT+CFUN=1,1` on COM1 (commands *to* the module get through even though its replies are
  garbled), or replug JB01 / press PWRKEY. QEMU attaches it automatically once it appears.
- **AT commands time out, `dmesg` in the VM shows `xhci_hcd ... ERROR Transfer event`**: the
  passthrough is wedged. `mac_vm/stop.sh && mac_vm/start.sh`.
- **`start.sh` says QEMU failed**: see `mac_vm/.state/qemu.log`. Only one VM can use port 2222/4444 at a time.
- **STATUS LED stays off**: on this kit that doesn't mean the module is off; check `mac_vm/at.sh AT`.

## Decoding QLog traces

`qlog_decode.py` runs on the Mac (plain Python 3, no dependencies) and pulls the SoftSIM-relevant
records out of a QLog AP log captured from the module: the APDUs the modem exchanges with the
SoftSIM (`REQ`/`RSP`), the SoftSIM's own log lines (`SS`) and the port's `ql_vsim` lines.

```sh
python3 mac_vm/qlog_decode.py 'Log(...).0000.bin'         # APDUs and SoftSIM logs
python3 mac_vm/qlog_decode.py 'Log(...).0000.bin' --all   # plus other SIM/SMS/STK/REFRESH records
```

## Building and flashing

The firmware is built with `docker-compose run --rm dev ./build.sh` from the repo root (use
`docker compose` if your Docker has the compose plugin). Output lands in
`LTE01R03A07_C_SDK_U/target/EG912UGL_AA_SOFTSIM_DEBUG_V1.0.0/`.

Flash with Quectel's **QDloader** (Linux, from Quectel support). It is private, so it is not
committed: extract it into `mac_vm/qdloader/` (git-ignored apart from its README). The VM
must run as root for this (it asks for your password):

```sh
mac_vm/stop.sh && mac_vm/start.sh --sudo  # QEMU as root, so it can take the download-mode device from macOS
mac_vm/flash.sh                       # flashes the full merge .pac from the last build
mac_vm/flash.sh path/to/other.pac     # or a specific image
QDLOADER_DIR=/path/to/QDloader_Linux_Android_V1.0.12 mac_vm/flash.sh   # if kept elsewhere
```

`flash.sh` builds QDloader from its source inside the VM on first use (`~/qdloader`), copies the
`.pac` into the VM, and runs `QDloader -f`. QDloader switches the module into download mode with
`AT+QDownLOAD=1`, backs up and restores the NV (IMEI, calibration; backup kept in `~/nv-backup`
in the VM), flashes, and resets the module. The script then waits for the module and checks it
with `AT+QGMR`, `AT+SOFTSIM=?` and `AT+CPIN?`. The QDloader output is saved to
`mac_vm/.state/flash.log`; a successful run ends with `Upgrade module successfully`.

> [!WARNING]
> A full flash reformats the module's file system
> (`patch/quecopen/reformat_filesystem_during_download.patch`), which **erases the provisioned
> SoftSIM profile**. The OCPU firmware has no AT file commands (`AT+QFLST` → `+CME ERROR: 58`),
> so the profile can't be backed up over AT first. Re-provision after flashing:
> `mac_vm/at.sh 'AT+SOFTSIM="<profile>"' 'AT+CFUN=1,1'`

Why root: in download mode the module is a plain CDC-ACM device (`0525:a4a7`), which macOS
claims with its own driver (`/dev/cu.usbmodem*`). A non-root QEMU can't detach it
(`libusb_detach_kernel_driver: -3 [ACCESS]` in `qemu.log`), so the VM can't configure the device
(`can't set config #1, error -32` in `dmesg`) and QDloader loops on
`USBDEVFS_CLAIMINTERFACE ... errno: 2`. `flash.sh` refuses to start unless QEMU runs as root, and
gives up after 5 minutes.

If a flash got stuck like that, nothing has been written yet: QDloader only sent
`AT+QDownLOAD=1`. Power-cycle the board and the module boots its existing firmware (and profile).

If the module is stuck or has no firmware, force download mode by connecting USB_BOOT to VDD_EXT
(through 4.7 kΩ) while rebooting (see Quectel's *EC200U&EG91xU Series Firmware Download Guide*).
