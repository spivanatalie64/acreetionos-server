# CLAUDE.md — AcreetionOS Server

## Overview

AcreetionOS Server is an auto-installing Arch Linux-based server ISO with a full
Cinnamon desktop experience. On first boot, it asks whether you want to keep the
GUI or strip to TTY-only mode — like Windows Server with Desktop Experience,
but with a choice.

## Key Concepts

### Auto-Installation
The ISO boots, auto-partitions the first available disk, installs everything,
and reboots. Zero interaction required.

The install itself is **Calamares running an unattended profile** — not a
separate pacstrap installer. `acreetionos-server-installer` is only a launcher:
it generates the credentials, starts `calamares -d`, and decides success from
the `shellprocess@done` marker (`/run/acreetionos-auto/success`) because
Calamares exits 0 even when a job fails.

- Profile: `airootfs/etc/calamares/` (no `show:` pages — job modules only).
- `partition` (local Python job, formerly acreetionos-storage; shadows the stock
  partition page) does the partitioning and fills the
  global storage keys the stock `mount`/`fstab`/`bootloader`/`grubcfg`/
  `initcpiocfg` modules read — that's the piece the removed partition page
  used to do.
- `acreetionos-preseed` sets username/locale global storage and stages the
  generated credentials for the chroot step.
- `acreetionos-server-config` (runs chrooted as `shellprocess@server-config`)
  is the port of the old `chroot_config.sh`: IAM users, sudoers, credentials,
  firewall, ssh hardening, services, DB init, timers, and the removal of
  live-boot artefacts (installer unit, tty1 root autologin, archiso sshd
  drop-in, Calamares profile). Locale/keyboard/timezone/grub/mkinitcpio are
  left to the stock Calamares modules.
- Disk selection: first eligible disk (skips the ISO's device, loop/ram/sr,
  disks < 8 GiB); override with `acreetionos.disk=/dev/sdX` on the kernel
  cmdline.

### First-Boot Onboarding ("Acreetion Experience")
The Acreetion Experience is a **Rust + GTK4 app** (`installer/acreetion-experience`,
built at ISO build time by `scripts/build-experience.sh`, staged as
`/usr/local/bin/acreetion-experience`). `acreetionos-firstboot` is just a
launcher that starts it in a minimal X session (openbox) on tty1.

On first boot after installation it runs BEFORE lightdm (no login prompt —
the console is root already). Fedora-style initial setup: shows the generated credentials
(`/root/.credentials.txt`), lets you set real passwords (root / admin /
dbadmin+webadmin+ops+backup, or explicitly keep the generated ones), hostname,
timezone, then asks:
- **Keep GUI**: light Cinnamon desktop + server tools
- **Strip to TTY**: Removes ~500MB of desktop packages, switches to multi-user.target

Runs once (marker `/etc/acreetionos-firstboot-done`, service disables itself).
From the second boot on, everything requires a normal login.

This is reversible:
- `sudo acreetionos-strip-gui` — remove GUI anytime
- `sudo acreetionos-install-gui` — reinstall GUI anytime

### Maintenance Tool
`sudo acreetionos-maintain` — one-stop shop for:
- System updates, cache cleaning, orphan removal
- Log inspection, SMART health, disk usage (ncdu)
- Firewall config (nftables), auto-update timers
- Docker management, SSL cert checks, DB status
- Network diagnostics, installed package overview

### Default Credentials
Passwords are generated at install time (32-char random). Displayed on screen
and saved to `/root/.credentials.txt` on the installed system. **Nothing is
hardcoded in the repository.**

### User Model (IAM-like)
Six dedicated users with group-based permissions — use the right user:
- `admin` (wheel,docker,libvirt) — full admin, sudo requires password
- `dbadmin` (postgres,mysql) — database operations, no sudo needed
- `webadmin` (http) — web server management, no sudo needed
- `ops` (docker,libvirt,journal) — containers + monitoring, no sudo needed
- `backup` (storage) — backup tools, no sudo needed
- `root` — everything, use sparingly

## Build Commands

- **Full build**: `./build.sh` — compiles the KPMCore release matching calamares' libkpmcore soname (auto-tracked) then builds ISO
- **Manual build**: `./mkarchiso.sh` — runs mkarchiso directly
- **Clean workspace**: `./refresh.sh` — removes work/ and out/

## Architecture

### Live ISO Components (airootfs/)
- `usr/local/bin/acreetionos-server-installer` — unattended Calamares launcher
- `usr/local/bin/acreetionos-server-config` — chroot config step (server config)
- `etc/calamares/` — unattended Calamares profile (settings, modules, branding)
- `usr/local/bin/acreetionos-server-display` — tty1 launcher for the
  **TTY-only installer**: runs `acreetion-experience --install-watch --tty`,
  which prints the banner and streams the installer journal on the console.
  No X / WM / GUI on the live image.
- `installer/acreetion-experience/` — Rust crate: `--install-watch --tty`
  (live installer screen, text — no GUI), `--install-watch` with a display
  (optional GTK log window, used by the GUI test) and `--onboarding`
  (first-boot GTK setup)
- `etc/systemd/system/acreetionos-server-installer.service` — triggers installer
- `etc/systemd/system/getty@tty1.service.d/autologin.conf` — root autologin

### Installed System Components (deployed by installer)
- `usr/local/bin/acreetionos-firstboot` — first-boot wizard (zenity/whiptail)
- `usr/local/bin/acreetionos-strip-gui` — removes desktop, drops to TTY
- `usr/local/bin/acreetionos-install-gui` — reinstalls desktop
- `usr/local/bin/acreetionos-maintain` — interactive maintenance tool
- `etc/systemd/system/acreetionos-firstboot.service` — triggers wizard on boot
- `etc/xdg/autostart/acreetionos-firstboot.desktop` — GUI autostart entry

### Package Profile
- **Desktop**: Light Cinnamon — core session/applets + nemo + gnome-terminal
  + lightdm; no xed/webapp-manager/gnome-system-monitor/fastfetch/pamac-gtk3
- **Display**: Xorg + Mesa + Vulkan + AMD/Intel/Nvidia drivers
- **Audio**: PipeWire + PulseAudio + ALSA
- **Services**: NetworkManager, OpenSSH, Docker, libvirt, chrony
- **Servers**: nginx, apache, mariadb, postgresql, redis, prometheus, grafana
- **Dev**: base-devel, git, go, rust, nodejs, python
- **Maintenance**: btop, ncdu, htop, tmux, screen, nftables, pkgfile, arch-audit
- **Backup**: restic, borg, timeshift, testdisk, ddrescue, fsarchiver

## Testing

See `tests/README.md`.

- `tests/gui/` — headless Docker + Xvfb GUI test of the Acreetion Experience
  (Rust + GTK4): `docker build -f tests/gui/Dockerfile -t acreetion-experience-test . && docker run --rm -v "$PWD/tests/gui/out:/out" acreetion-experience-test`
- `tests/vm/` — full-stack QEMU/KVM ISO test: `tests/vm/test-iso.sh <iso> [outdir]`
  (boots the live ISO, unattended install, reboot into the installed disk,
  screenshots via QMP every 20s)
