#!/usr/bin/env bash
# Clean the build workspace (work/ and out/).
#
# Unmount anything still mounted under work/ FIRST. A killed or aborted
# mkarchiso leaves bind mounts (/dev, /run, /run/udev, /proc, /sys) inside
# the chroot; `rm -rf work/` then walks through those bind mounts and
# deletes the HOST's /dev and /run contents — that actually happened on the
# build server (devtmpfs wiped, /run/systemd gone, required a reboot).
# If mounts are still present after trying, refuse to delete rather than
# risk wiping the host again.
set -u

if command -v findmnt >/dev/null 2>&1; then
    while IFS= read -r mnt; do
        [ -n "${mnt}" ] || continue
        umount -l "${mnt}" 2>/dev/null || umount "${mnt}" 2>/dev/null || true
    done < <(findmnt -n -o TARGET -R work 2>/dev/null | sort -r)

    leftover="$(findmnt -n -o TARGET -R work 2>/dev/null || true)"
    if [ -n "${leftover}" ]; then
        echo "refresh.sh: mounts still active under work/ — not deleting (need root / umount):" >&2
        echo "${leftover}" >&2
        exit 1
    fi
fi

rm -rf work/ && rm -rf out/
