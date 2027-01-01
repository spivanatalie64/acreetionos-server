#!/usr/bin/env bash
# AcreetionOS Server ISO build.
#
# Compiles the KPMCore release matching calamares' libkpmcore soname first —
# see scripts/build-kpmcore-compat.sh for why the ISO needs that library
# staged into airootfs before mkarchiso packs the profile.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

./scripts/build-kpmcore-compat.sh
# Rust + GTK4 app: the Acreetion Experience (installer watch + onboarding).
./scripts/build-experience.sh

./refresh.sh -j && ./mkarchiso.sh
# sudo rm /var/cache/pacman/pkg/*
sudo rm -rf ./work

