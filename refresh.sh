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

# Absolute, so the prefix match does not depend on how work/ was spelled.
# -m: a missing work/ is fine — there is nothing mounted and nothing to lose.
work_abs="$(realpath -m work)"

# Mounts at or under work/, deepest first.
#
# Not `findmnt -R work`: with util-linux 2.42 a positional target plus -R
# returns NOTHING when the path is not itself a mountpoint, so this guard
# silently did nothing and rm -rf still walked into the chroot's bind
# mounts (reproduced in a private mount namespace: the marker files inside
# the mounts were deleted). Matching the prefix against the full target
# list works on every util-linux. `--target -R` would also find them but
# prints the containing mount as the tree root — the prefix match keeps
# the host filesystem out of the umount list.
mounts_under_work() {
    # -l: without it findmnt prints the tree-drawing glyphs, and the paths
    # never match the prefix.
    findmnt -n -l -o TARGET 2>/dev/null |
        awk -v root="${work_abs}" '$0 == root || index($0, root "/") == 1 { print }' |
        sort -r
}

if command -v findmnt >/dev/null 2>&1; then
    while IFS= read -r mnt; do
        [ -n "${mnt}" ] || continue
        umount -l "${mnt}" 2>/dev/null || umount "${mnt}" 2>/dev/null || true
    done < <(mounts_under_work)

    leftover="$(mounts_under_work)"
    if [ -n "${leftover}" ]; then
        echo "refresh.sh: mounts still active under work/ — not deleting (need root / umount):" >&2
        echo "${leftover}" >&2
        exit 1
    fi
fi

rm -rf work/ && rm -rf out/
