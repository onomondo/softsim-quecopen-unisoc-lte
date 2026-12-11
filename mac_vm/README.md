# Dev VM for Quectel UIS8910/8915 modules

A small headless Ubuntu VM (QEMU on macOS) that gets a Quectel module's USB device passed
through. Inside the VM, Linux's `option` driver exposes the module's USB serial ports, giving a
clean channel for AT commands and APDUs to the SoftSIM, without depending on a dev kit's RS-232
port.

## Supported modules

The VM scripts should work with any UIS8910/8915 module the QuecOpen SDK in this repo
(`LTE01R03A07_C_SDK_U`) covers (EC200U, EC600U, EC020U, EG070U, EG700U, EG912U, EG915U): by the
SDK and QDloader, they all enumerate as `2c7c:0901` in normal mode and as `0525:a4a7` in download
mode. Only the EG912U (EG912UGL_AA dev kit) has been tested.

SoftSIM firmware can only be built for the models with a vSIM core image in `patch/cores/`
(EG912UGL_AA, EG912UEAL_AC, EG915UEU_AB, EG915ULA_AB, EC200UEU_AA). The UIS8850 modules (EC800G,
EC600G) need a different SDK and enumerate with different USB IDs, which `setup.sh` and
`start.sh` don't cover.

The scripts are plain Linux shell and Python, so they should carry over to a self-hosted CI
runner with a module attached.

## Requirements

- Apple Silicon Mac with Homebrew and QEMU: `brew install qemu`
- The module's USB connected to the Mac and the module powered (on the EG912U dev kit: DC
  adapter, micro-USB cable in **JB01**)

## Usage

```sh
mac_vm/setup.sh     # once: downloads Ubuntu 24.04 arm64 (~620 MB, checksum-verified), creates disk, SSH key, cloud-init seed
mac_vm/start.sh     # boot headless in the background; waits for SSH and prints whether the module is attached
mac_vm/at.sh 'AT+QGMR' 'AT+CPIN?' 'AT+QCCID'            # send AT commands from the Mac
mac_vm/at.sh 'AT+CSIM=14,"00A40004023F00"'              # send an APDU to the SoftSIM (SELECT MF)
AT_PORT=/dev/quectel-at2 mac_vm/at.sh ATI               # use another port in the VM
mac_vm/ssh.sh       # shell in the VM (e.g. picocom -b 115200 /dev/quectel-at)
mac_vm/stop.sh      # shut the VM down
```

`at.sh` prints each command and reply, and exits non-zero if any command returns `ERROR` or times out.

With more than one module connected, the ID-based passthrough takes whichever matches first.
Pin the VM to one module by its USB port with `MODULE_USB=<bus>:<port> mac_vm/start.sh`. Start
the VM once without it and run `echo 'info usbhost' | nc 127.0.0.1 4444` to read the bus and
port. The module should stay on the same port in download mode, so flashing keeps working
(not yet verified with `MODULE_USB`). One VM drives one
module at a time (it always uses ports 2222 and 4444).

All VM state (base image, disk, SSH key, logs) lives in `mac_vm/.state/`, which is git-ignored.
Delete `mac_vm/.state/disk.qcow2` and `mac_vm/.state/efivars.fd` and re-run `setup.sh` for a fresh VM
without downloading the image again.

## What's inside the VM

| Item | Details |
|---|---|
| OS | Ubuntu 24.04 arm64 cloud image, 2 vCPU, 1 GB RAM, hardware-accelerated (HVF) |
| Login | user `dev`, passwordless sudo, key in `mac_vm/.state/id_ed25519`, SSH on `127.0.0.1:2222` |
| USB passthrough | `2c7c:0901` (UIS8910/8915 modules, normal mode) and `0525:a4a7` (UIS8910/8915 download mode, used while flashing), attached whenever they appear on the Mac |
| Serial driver | `option` (from `linux-modules-extra`), loaded at boot, bound to `2c7c:0901` |
| Stable port names | `/dev/quectel-at` (interface 2, the AT port on all models) and `/dev/quectel-at2` (interface 8, a second AT port, verified on the EG912U only) |
| Packages | `python3-serial`, `picocom`, `usbutils`, plus `git`, `build-essential`, `libusb-1.0-0-dev` for building flashing tools |
| ModemManager | disabled: it probes and locks the module's ports and wedged the USB passthrough |
| QEMU monitor | `nc 127.0.0.1 4444` (e.g. `info usb`, `info usbhost`) |

The EG912U exposes 7 USB serial ports (`/dev/ttyUSB0`–`6`): interfaces 2 and 8 answer AT
commands; interfaces 5 and 6 (`ttyUSB3`, `ttyUSB4`) carry binary diag/trace data.

## Troubleshooting

- **`Module USB not attached`**: check that the Mac sees the module at all with
  `ioreg -p IOUSB` (the EG912U lists itself as `Android`). The module's USB tends to drop out when the VM stops. Reboot the module so it re-enumerates: replug its USB
  or press PWRKEY (on the EG912U dev kit, `AT+CFUN=1,1` on COM1 also works: commands *to* the
  module get through even though its replies are garbled). QEMU attaches it automatically once it appears.
- **AT commands time out, `dmesg` in the VM shows `xhci_hcd ... ERROR Transfer event`**: the
  passthrough is wedged (seen before ModemManager was disabled). `mac_vm/stop.sh && mac_vm/start.sh`.
- **`start.sh` says QEMU failed**: see `mac_vm/.state/qemu.log`. Only one VM can use port 2222/4444 at a time.
- **STATUS LED stays off**: on the EG912U dev kit that doesn't mean the module is off; check `mac_vm/at.sh AT`.

## Decoding QLog traces

`qlog_decode.py` runs on the Mac (plain Python 3, no dependencies) and pulls the SoftSIM-relevant
records out of a QLog AP log captured from the module: the APDUs the modem exchanges with the
SoftSIM (`REQ`/`RSP`), the SoftSIM's own log lines (`SS`) and the port's `ql_vsim` lines.

```sh
python3 mac_vm/qlog_decode.py 'Log(...).0000.bin'         # APDUs and SoftSIM logs
python3 mac_vm/qlog_decode.py 'Log(...).0000.bin' --all   # plus other SIM/SMS/STK/REFRESH records
```

## Building and flashing

The firmware is built with `docker compose run --rm dev ./build.sh` from the repo root (or
`docker-compose` on older Docker installs). Output lands in
`LTE01R03A07_C_SDK_U/target/<MODEL>_SOFTSIM_DEBUG_V1.0.0/` (`build.sh` sets the version label).

`build.sh` builds for the EG912UGL_AA by default; pass another model as its argument, e.g.
`./build.sh EG915UEU_AB` (any model with a vSIM core image in `patch/cores/`).
Builds for different models sit side by side in `target/`, so `flash.sh` then needs the model.

Flash with Quectel's **QDloader** (Linux, from Quectel support). It is private, so it is not
committed: extract it into `mac_vm/qdloader/` (git-ignored apart from its README). The VM
must run as root for this (it asks for your password):

```sh
mac_vm/stop.sh && mac_vm/start.sh --sudo  # QEMU as root, so it can take the download-mode device from macOS
mac_vm/flash.sh                       # the full merge .pac from target/, if only one model is built
mac_vm/flash.sh EG915UEU_AB           # the newest merge .pac built for that model
mac_vm/flash.sh path/to/other.pac     # or a specific image, e.g. target/<MODEL>_SOFTSIM_DEBUG_V1.0.0/app/*_APP.pac
QDLOADER_DIR=/path/to/QDloader_Linux_Android_V1.0.12 mac_vm/flash.sh   # if kept elsewhere
```

`flash.sh` builds QDloader from its source inside the VM on first use (`~/qdloader`), copies the
`.pac` into the VM, and runs `QDloader -f`. QDloader switches the module into download mode with
`AT+QDownLOAD=1`, backs up and restores the NV (IMEI, calibration; backup kept in `~/nv-backup`
in the VM), flashes, and resets the module. The script then waits for the module and checks it
with `AT+QGMR`, `AT+SOFTSIM=?` and `AT+CPIN?`. The QDloader output is saved to
`mac_vm/.state/flash.log`; a successful run ends with `Upgrade module successfully`.

QDloader doesn't check that the image matches the module's model, so make sure the `.pac` was
built for the module you have connected.

> [!WARNING]
> Flashing an image built by `build.sh`, app-only images included, reformats the module's file
> system: `patch/quecopen/reformat_filesystem_during_download.patch` builds this into the image's
> FDL2, which runs at the start of each download. This **erases the provisioned SoftSIM
> profile**. The firmware doesn't answer the AT file commands (`AT+QFLST` → `+CME ERROR: 58`), so
> the profile can't be backed up over AT first. Re-provision after flashing:
> `mac_vm/at.sh 'AT+SOFTSIM="<profile>"' 'AT+CFUN=1,1'`

Why root: in download mode the module is a plain CDC-ACM device (`0525:a4a7`), which macOS
claims with its own driver (`/dev/cu.usbmodem*`). A non-root QEMU can't detach it
(`libusb_detach_kernel_driver: -3 [ACCESS]` in `qemu.log`), so the VM can't configure the device
(`can't set config #1, error -32` in `dmesg`) and QDloader loops on
`USBDEVFS_CLAIMINTERFACE ... errno: 2`. So `flash.sh` refuses to start unless QEMU runs as root.

`flash.sh` stops QDloader after 5 minutes. If it timed out before writing anything (the log shows
no download progress), power-cycle the board: the module boots its existing firmware and profile.

If the module is stuck or has no firmware, force download mode by connecting USB_BOOT to VDD_EXT
(through 4.7 kΩ) while rebooting (see Quectel's *EC200U&EG91xU Series Firmware Download Guide*).
