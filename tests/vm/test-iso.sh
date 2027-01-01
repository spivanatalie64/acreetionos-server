#!/usr/bin/env bash
# Full-stack VM test: boot the AcreetionOS Server ISO in QEMU/KVM, let the
# unattended Calamares install run, then watch it reboot into the installed
# disk and screenshot the Acreetion Experience (install-watch on the live
# ISO, onboarding on first boot of the installed system).
#
# Screenshots (ppm -> png) and the serial log go to <outdir>.
#
# Usage: tests/vm/test-iso.sh <path/to/AcreetionOS-Server-1.0-x86_64.iso> [outdir]
#
# Requires: qemu-system-x86_64, qemu-img, python3, ImageMagick (convert).
# KVM if available (/dev/kvm); otherwise TCG — slow but works.
set -euo pipefail

ISO="${1:?usage: test-iso.sh <iso> [outdir]}"
OUT="${2:-${PWD}/vm-out}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QMP_CMD="${HERE}/qmpcmd.py"
DURATION="${VM_TEST_MINUTES:-25}"   # how long to keep sampling

for tool in qemu-system-x86_64 qemu-img convert python3; do
    command -v "${tool}" >/dev/null || { echo "missing ${tool}" >&2; exit 1; }
done
[ -r "${ISO}" ] || { echo "ISO not readable: ${ISO}" >&2; exit 1; }

mkdir -p "${OUT}"
rm -f "${OUT}"/disk.qcow2 "${OUT}"/qmp.sock "${OUT}"/serial.log "${OUT}"/shot-*.png
qemu-img create -f qcow2 "${OUT}/disk.qcow2" 20G >/dev/null

# shellcheck disable=SC2054  # these are qemu argv tokens, commas are inside the values
QEMU_OPTS=(
    -machine q35
    -smp 4 -m 4096
    -drive "file=${OUT}/disk.qcow2,if=virtio,format=qcow2"
    -cdrom "${ISO}"
    # first boot from the CD (live ISO); after the installer's reboot falls
    # back to the default order -> hard disk (the installed system)
    -boot once=d
    -display none -vga std
    -qmp "unix:${OUT}/qmp.sock,server=on,wait=off"
    -serial "file:${OUT}/serial.log"
    -nic user,model=virtio-net-pci
)
if [ -r /dev/kvm ]; then
    QEMU_OPTS+=(-enable-kvm -cpu host)
    echo "[vm] KVM acceleration on"
else
    QEMU_OPTS+=(-cpu max)
    echo "[vm] no /dev/kvm — TCG emulation (slow, ~10x longer)"
fi

qemu-system-x86_64 "${QEMU_OPTS[@]}" >/dev/null 2>&1 &
QEMU_PID=$!
cleanup() { kill "${QEMU_PID}" 2>/dev/null || true; }
trap cleanup EXIT

shot() {  # shot <seconds>
    local name ppm
    name="$(printf '%04d' "$1")"
    ppm="${OUT}/shot-${name}.ppm"
    python3 "${QMP_CMD}" "${OUT}/qmp.sock" screendump "filename=${ppm}" >/dev/null 2>&1 || return 0
    convert "${ppm}" "${OUT}/shot-${name}.png" 2>/dev/null && rm -f "${ppm}"
}

# Timeline (KVM): live boot + install-watch ~1-2 min, unattended install
# 3-10 min, auto-reboot into the installed disk, first-boot onboarding on
# tty1. Sample every 20s and keep the screenshots named by elapsed time.
echo "[vm] booting live ISO + installing (this takes a while)…"
TOTAL=$(( DURATION * 60 ))
t=0
while [ "${t}" -lt "${TOTAL}" ]; do
    sleep 20
    t=$(( t + 20 ))
    if ! kill -0 "${QEMU_PID}" 2>/dev/null; then
        echo "[vm] qemu exited early — see ${OUT}/serial.log"
        break
    fi
    shot "${t}"
    echo "[vm] shot-$(printf '%04d' "${t}").png (t=${t}s)"
done

echo "[vm] done. Screenshots and serial log in ${OUT}"
