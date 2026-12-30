#!/usr/bin/env bash
# AcreetionOS Server ISO build.
#
# Compiles the KPMCore 26.08 compatibility library first — see
# scripts/build-kpmcore-compat.sh for why the ISO needs libkpmcore.so.13
# staged into airootfs before mkarchiso packs the profile.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

./scripts/build-kpmcore-compat.sh

./refresh.sh -j && ./mkarchiso.sh
# sudo rm /var/cache/pacman/pkg/*
sudo rm -rf ./work

