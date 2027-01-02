"""AcreetionOS Server — unattended disk setup.

Calamares' partition module is a view module: it only fills global storage
(partitions, firmwareType, efiSystemPartition, bootLoader) once its page has
been shown and left. The unattended profile shows no pages, so this job does
the partitioning the server wants and writes the same global storage keys the
stock mount / fstab / grubcfg / bootloader / initcpiocfg modules read.

Everything after this point — mounting, fstab, unpackfs, bootloader, initcpio
— is the stock Calamares code the desktop installer runs. That is the point
of doing it this way instead of keeping a second partitioner around.

Layout is the same one the old server installer produced:
  UEFI:  GPT, 1 GiB FAT32 ESP (section 1, flag esp) + ext4 root (section 2)
  BIOS:  MBR, single ext4 root partition with the boot flag
No swap (partitionChoices -> swap: none), matching the desktop profile which
also installs without swap.
"""

import os
import re
import subprocess
import time

import libcalamares

# Anything smaller than this isn't a server disk worth wiping; mirrors the
# 8.0 GiB `requiredStorage` the desktop's partition.conf asks for.
MIN_DISK_BYTES = 8 * 1024 ** 3

# /sys/block entries that are not physical disks: loop devices (the live ISO
# squashfs, snap mounts), ram disks, optical drives, device-mapper, md raid.
NOT_A_DISK_PREFIXES = ("loop", "ram", "zram", "sr", "fd", "dm-", "md", "nbd")


def pretty_name():
    return "Partitioning the target disk."


def _run(cmd, check=True):
    libcalamares.utils.debug("storage: " + " ".join(cmd))
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if check and proc.returncode != 0:
        raise RuntimeError("%s failed (%d): %s" % (cmd[0], proc.returncode, proc.stdout.strip()))
    return proc


def _cmdline_disk():
    """acreetionos.disk=/dev/sdX on the kernel cmdline wins over everything."""
    try:
        with open("/proc/cmdline", "r") as f:
            for token in f.read().split():
                if token.startswith("acreetionos.disk="):
                    return token.split("=", 1)[1]
    except OSError:
        pass
    return ""


def _iso_disk_names():
    """Name(s) of the disk the live ISO is running from — never a target.

    /run/archiso/bootmnt is the mounted ISO image. Its source can be a whole
    optical device (/dev/sr0), a partition on a USB stick (/dev/sda1) or a
    loop device; take the parent disk for the partition case so we don't wipe
    the stick we're installing off of.
    """
    names = set()
    try:
        src = _run(["findmnt", "-n", "-o", "SOURCE", "/run/archiso/bootmnt"], check=False)
        src = src.stdout.strip()
    except Exception:
        src = ""
    if src.startswith("/dev/"):
        dev = src.split("[", 1)[0]
        names.add(os.path.basename(dev))
        parent = _run(["lsblk", "-no", "PKNAME", dev], check=False).stdout.strip()
        if parent:
            names.add(parent)
        # /dev/sda1 -> sda; /dev/nvme0n1p1 -> nvme0n1
        stripped = re.sub(r"p?\d+$", "", os.path.basename(dev))
        names.add(stripped)
    return names


def _disk_size_bytes(name):
    try:
        with open("/sys/block/%s/size" % name) as f:
            return int(f.read().strip()) * 512
    except (OSError, ValueError):
        return 0


def _candidate_disks():
    excluded = _iso_disk_names()
    candidates = []
    for name in sorted(os.listdir("/sys/block")):
        if name.startswith(NOT_A_DISK_PREFIXES):
            continue
        if name in excluded:
            continue
        if not os.path.exists("/sys/block/%s/device" % name):
            continue
        size = _disk_size_bytes(name)
        if size < MIN_DISK_BYTES:
            libcalamares.utils.debug("storage: skipping %s (%d bytes, too small)" % (name, size))
            continue
        candidates.append(name)
    return candidates


def _choose_disk(conf):
    forced = _cmdline_disk() or conf.get("disk", "") or ""
    if forced:
        if not os.path.exists(forced) and not os.path.exists("/dev/" + forced):
            raise RuntimeError("requested disk %s does not exist" % forced)
        return forced if forced.startswith("/dev/") else "/dev/" + forced

    candidates = _candidate_disks()
    if not candidates:
        raise RuntimeError("no suitable disk found")
    return "/dev/" + candidates[0]


def _part_name(disk, number):
    # nvme0n1 / mmcblk0 end in a digit, so the partition is <disk>p<N>;
    # sda/vda don't, so it's <disk><N>.
    sep = "p" if disk[-1].isdigit() else ""
    return "%s%s%d" % (disk, sep, number)


def _wait_for(path, timeout=15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(path):
            return
        time.sleep(0.2)
    raise RuntimeError("partition device %s never appeared" % path)


def _uuid(dev):
    out = _run(["blkid", "-s", "UUID", "-o", "value", dev]).stdout.strip()
    if not out:
        raise RuntimeError("could not read UUID of %s" % dev)
    return out


def _partition(disk, firmware, efi_mib):
    # Wipe old signatures and the first 10 MiB. Same as the old installer:
    # leftover GPT/MBR signatures on a reused disk otherwise confuse parted
    # and the kernel's partition scan.
    _run(["wipefs", "-a", disk], check=False)
    with open(disk, "wb") as dev:
        dev.write(b"\0" * (10 * 1024 * 1024))

    if firmware == "efi":
        _run(["parted", "-s", disk, "mklabel", "gpt"])
        _run(["parted", "-s", disk, "mkpart", "ESP", "fat32", "1MiB", "%dMiB" % efi_mib])
        _run(["parted", "-s", disk, "set", "1", "esp", "on"])
        _run(["parted", "-s", disk, "mkpart", "root", "ext4", "%dMiB" % efi_mib, "100%"])
        esp = _part_name(disk, 1)
        root = _part_name(disk, 2)
    else:
        # msdos wants a partition *type* first (primary/extended/logical)
        # where GPT takes a name — `mkpart root ...` died with
        # "parted: invalid token: root / Expecting a partition type."
        _run(["parted", "-s", disk, "mklabel", "msdos"])
        _run(["parted", "-s", disk, "mkpart", "primary", "ext4", "1MiB", "100%"])
        _run(["parted", "-s", disk, "set", "1", "boot", "on"])
        esp = None
        root = _part_name(disk, 1)

    _run(["partprobe", disk], check=False)
    _run(["udevadm", "settle"], check=False)

    _wait_for(root)
    if esp:
        _wait_for(esp)
        _run(["mkfs.fat", "-F32", "-n", "ACREETION_ESP", esp])
    _run(["mkfs.ext4", "-F", "-L", "ACREETION_ROOT", root])
    return root, esp


def run():
    try:
        conf = libcalamares.job.configuration
        gs = libcalamares.globalstorage

        firmware = "efi" if os.path.isdir("/sys/firmware/efi") else "bios"
        disk = _choose_disk(conf)
        efi_mib = int(conf.get("efiSizeMiB", 1024))

        libcalamares.utils.debug("storage: target disk %s (%s)" % (disk, firmware))
        root_dev, esp_dev = _partition(disk, firmware, efi_mib)

        root_uuid = _uuid(root_dev)
        partitions = [{
            "device": root_dev,
            "fs": "ext4",
            "fsName": "ext4",
            "uuid": root_uuid,
            "label": "ACREETION_ROOT",
            "claimed": True,
            "mountPoint": "/",
        }]

        if esp_dev:
            partitions.insert(0, {
                "device": esp_dev,
                "fs": "fat32",
                "fsName": "fat32",
                "uuid": _uuid(esp_dev),
                "label": "ACREETION_ESP",
                "claimed": True,
                "mountPoint": "/boot/efi",
            })

        # The global storage contract the stock job modules rely on:
        #  - mount        reads firmwareType, efiSystemPartition, partitions
        #                 and sets rootMountPoint/mountOptionsList from them
        #  - fstab        reads partitions, partitionChoices, mountOptionsList
        #  - bootloader   EFI needs firmwareType=efi + efiSystemPartition +
        #                 a partition mounted there; BIOS needs bootLoader with
        #                 the installPath (the disk MBR goes on)
        #  - grubcfg/initcpiocfg/initcpio read partitions + rootMountPoint
        gs.insert("firmwareType", firmware)
        gs.insert("partitions", partitions)
        gs.insert("partitionChoices", {"swap": "none"})
        gs.insert("bootLoader", {"installPath": disk})
        if firmware == "efi":
            gs.insert("efiSystemPartition", "/boot/efi")

        libcalamares.utils.debug("storage: done, root=%s uuid=%s" % (root_dev, root_uuid))
        return None
    except Exception as e:
        return ("Storage setup failed", str(e))
