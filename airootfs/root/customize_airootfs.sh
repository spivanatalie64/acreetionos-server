#!/usr/bin/env bash
# Regenerate initramfs explicitly — the mkinitcpio post-transaction hook
# segfaults in the pacstrap chroot, so we run it here via arch-chroot
# where /proc, /sys, and /dev are properly mounted.
set -e -u

mkinitcpio -p linux

# The KPMCore compatibility files are staged into airootfs by
# scripts/build-kpmcore-compat.sh, but mkarchiso copies the profile's
# airootfs with `cp -af --no-preserve=ownership,mode` — so everything gets
# 0644/0755 by umask and the exec bits are lost. Shared libraries load fine
# without +x, but kpmcore_externalcommand is executed (dbus/polkit helper),
# so put the bits back. Arch's kpmcore package ships these 755.
chmod 755 /usr/lib/libexec/kpmcore_externalcommand 2>/dev/null || true
chmod 755 /usr/lib/libkpmcore.so.* 2>/dev/null || true
chmod 755 /usr/lib/qt6/plugins/kpmcore/*.so 2>/dev/null || true

# Same story for the Acreetion Experience binary staged by
# scripts/build-experience.sh — mkarchiso's cp strips the exec bit.
chmod 755 /usr/local/bin/acreetion-experience 2>/dev/null || true
