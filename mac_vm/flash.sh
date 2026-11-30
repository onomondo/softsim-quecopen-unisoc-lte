#!/bin/sh
# Flash a .pac onto a Quectel UIS8910/8915 module (EC200U, EC600U, EG912U, EG915U, ...) from
# the Mac, through the dev VM, using Quectel's QDloader.
#
#   mac_vm/flash.sh                       the full (merge) .pac from ./build.sh, if only one model is built
#   mac_vm/flash.sh EG915UEU_AB           newest merge .pac built for that model
#   mac_vm/flash.sh path/to/firmware.pac  a specific image (e.g. the app-only .pac in target/*/app/)
#
# QDloader sends AT+QDownLOAD=1 itself, flashes over USB (download mode = 0525:a4a7, passed
# through by mac_vm/start.sh), backs up and restores the module's NV (IMEI, calibration) and
# resets the module when done. It does not check the model: the image must match the module.
#
# NOTE: every flash, app-only included, reformats the module's file system (patch/quecopen/
# reformat_filesystem_during_download.patch builds this into FDL2), which erases a provisioned
# SoftSIM profile. Re-provision afterwards with: mac_vm/at.sh 'AT+SOFTSIM="<profile>"' 'AT+CFUN=1,1'
#
# QDloader is private Quectel software: extract it into mac_vm/qdloader/ (git-ignored, see the
# README there) or point QDLOADER_DIR at it. It is built from source inside the VM once.
set -eu

V="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$V/.." && pwd)"
TARGETS="$ROOT/LTE01R03A07_C_SDK_U/target"
QDLOADER_DIR="${QDLOADER_DIR:-$V/qdloader}"

# Newest *_merge.pac under target/<pattern>/ (build_all.sh names the folder <MODEL>_<VERSION>)
newest_merge_pac() {
    # shellcheck disable=SC2086  # $1 is a glob on purpose
    ls -t $TARGETS/$1/*_merge.pac 2>/dev/null | head -n 1
}

case "${1:-}" in
    "")     # Only guess when one model has been built: a .pac for the wrong model must not be flashed
            # shellcheck disable=SC2012
            MODELS="$(ls -d "$TARGETS"/*/ 2>/dev/null | while read -r d; do
                ls "$d"*_merge.pac >/dev/null 2>&1 && basename "$d"; done)"
            case "$(printf '%s\n' "$MODELS" | grep -c .)" in
                0) echo "No merge .pac in $TARGETS: run ./build.sh first" >&2; exit 1 ;;
                1) PAC="$(newest_merge_pac '*')" ;;
                *) printf 'Builds for several models; pass the model, e.g. %s EG912UGL_AA:\n%s\n' \
                       "$0" "$MODELS" >&2; exit 1 ;;
            esac ;;
    *.pac)  PAC="$1" ;;
    *)      PAC="$(newest_merge_pac "${1}_*")"
            [ -n "$PAC" ] || { echo "No merge .pac built for $1 in $TARGETS" >&2; exit 1; } ;;
esac
[ -f "$PAC" ] || { echo "No such .pac: $PAC" >&2; exit 1; }
echo "Image: ${PAC#"$ROOT/"}"

# Download mode only passes through when QEMU runs as root (see start.sh). Check before
# QDloader sends AT+QDownLOAD=1, or the module gets stuck in download mode.
PID="$(cat "$V/.state/qemu.pid" 2>/dev/null || true)"
[ -n "$PID" ] && [ "$(ps -o user= -p "$PID" 2>/dev/null)" = root ] || {
    echo "The VM must run as root to flash: mac_vm/stop.sh && mac_vm/start.sh --sudo" >&2; exit 1; }

# Build QDloader in the VM if it isn't there yet
if ! "$V/ssh.sh" 'test -x ~/qdloader/QDloader'; then
    [ -f "$QDLOADER_DIR/main.c" ] || {
        echo "QDloader source not found in $QDLOADER_DIR (see mac_vm/qdloader/README.md)" >&2; exit 1; }
    echo "Building QDloader in the VM from $QDLOADER_DIR"
    COPYFILE_DISABLE=1 tar -C "$QDLOADER_DIR" --exclude='./QDloader' --exclude='./README.md' -cf - . \
        | "$V/ssh.sh" 'rm -rf ~/qdloader && mkdir -p ~/qdloader && tar -C ~/qdloader -xf - 2>/dev/null && make -C ~/qdloader >/dev/null'
fi

"$V/ssh.sh" 'test -e /dev/quectel-at' || {
    echo "Module not attached to the VM (no /dev/quectel-at). Replug its USB or reboot the module." >&2; exit 1; }

echo "Before:"; "$V/at.sh" 'AT+QGMR' || true

echo "Copying $(basename "$PAC") ($(du -h "$PAC" | cut -f1)) to the VM"
"$V/ssh.sh" 'cat > /tmp/fw.pac' < "$PAC"

echo "Flashing (takes ~1 minute; do not unplug)"
# QDloader retries forever if it can't reach the module, so cap it at 5 minutes
# and drop its repeated scan lines from the log.
"$V/ssh.sh" 'mkdir -p ~/nv-backup && cd ~/qdloader && sudo timeout 300 ./QDloader -f /tmp/fw.pac -x ~/nv-backup' 2>&1 \
    | awk '$0 != prev { print } { prev = $0 }' | tee "$V/.state/flash.log"
grep -q 'Upgrade module successfully' "$V/.state/flash.log" || { echo "Flash FAILED, see $V/.state/flash.log" >&2; exit 1; }

printf 'Waiting for the module to boot'
i=0
until "$V/ssh.sh" 'test -e /dev/quectel-at'; do
    i=$((i + 1)); [ $i -gt 60 ] && { echo " timed out" >&2; exit 1; }
    printf '.'; sleep 2
done
sleep 10   # let the modem stack and SoftSIM come up
echo
echo "After:"; "$V/at.sh" 'AT+QGMR' 'AT+SOFTSIM=?' 'AT+CPIN?'
