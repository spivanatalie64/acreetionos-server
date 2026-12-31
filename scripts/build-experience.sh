#!/usr/bin/env bash
# Build the Acreetion Experience (Rust + GTK4) and stage the binary into the
# ISO profile's airootfs at usr/local/bin/acreetion-experience.
#
# Cargo.lock is committed — --locked keeps the dependency set reproducible.
# Target dir lives under work/ (gitignored, wiped by refresh.sh) so the tree
# stays clean.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="${REPO_ROOT}/installer/acreetion-experience"
TARGET="${REPO_ROOT}/work/experience-target"
DEST="${REPO_ROOT}/airootfs/usr/local/bin/acreetion-experience"

log() { echo "[experience] $*"; }
die() { echo "[experience] error: $*" >&2; exit 1; }

command -v cargo >/dev/null || die "cargo is missing — pacman -S --needed rust"
command -v pkg-config >/dev/null || die "pkg-config is missing — pacman -S --needed pkgconf"
pkg-config --exists gtk4 || die "gtk4 dev files are missing — pacman -S --needed gtk4"

log "building acreetion-experience (Rust + GTK4)"
CARGO_TARGET_DIR="${TARGET}" cargo build --release --locked \
    --manifest-path "${CRATE}/Cargo.toml"

install -Dm755 "${TARGET}/release/acreetion-experience" "${DEST}"
log "staged airootfs/usr/local/bin/acreetion-experience"
