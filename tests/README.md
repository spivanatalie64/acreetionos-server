# Tests

Two layers, both runnable without touching the host:

## 1. `tests/gui/` — headless Docker GUI test (fast, sustainable)

Docker + Xvfb: a throwaway Arch container where the Acreetion Experience
(Rust + GTK4 app) runs as root exactly like it does on the live ISO / first
boot. xdotool drives the real window (clicks the bottom-right primary button
of each wizard page, types into entries), ImageMagick screenshots every page,
and the assertions check what the app actually did — `chpasswd` calls,
`hostnamectl`, `timedatectl`, `/root/.credentials.txt` rewrite, `/etc/hosts`,
the onboarding marker. `timedatectl`/`hostnamectl`/`chpasswd`/`journalctl`
are logging stubs because a container has no systemd.

```bash
docker build -f tests/gui/Dockerfile -t acreetion-experience-test .
docker run --rm -v "$PWD/tests/gui/out:/out" acreetion-experience-test
```

Screenshots land in `tests/gui/out/` (01-welcome … 08-install-watch).
Exit code 0 = all assertions passed.

Covers: `--onboarding` (all pages, password change, hostname, timezone, marker)
and `--install-watch` (window + fake journal stream).
Does NOT cover: the install itself, Xorg under the live ISO, systemd.

## 2. `tests/vm/` — full-stack QEMU test (slow, real)

Boots the real server ISO with KVM (or TCG), lets the unattended Calamares
install run, then lets it reboot into the installed disk and samples
screenshots every 20s via QMP `screendump`:

```bash
tests/vm/test-iso.sh /path/to/AcreetionOS-Server-1.0-x86_64.iso ./vm-out
```

Output: `shot-NNNN.png` timeline + `serial.log` + the `disk.qcow2`.
Uses `-boot order=dc`, 4 GiB RAM, 20 GiB disk, virtio.
`VM_TEST_MINUTES=25` controls how long to sample.

Covers: boot, installer screen, unattended install, reboot, first-boot
onboarding. Screenshots are visual — check them by eye (or wait for the
pixel-assert layer to be added).
