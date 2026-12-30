#!/usr/bin/env bash
# Build KPMCore 26.08.0 so the live rootfs has libkpmcore.so.13.
#
# WHY THIS EXISTS
# The calamares 3.3.8 package in the personal repo is linked against
# libkpmcore.so.13 — the soname of KPMCore 26.08, the last release with
# SOVERSION 13. The repo's kpmcore package has since moved to 26.12, which
# bumped SOVERSION to 14 (libkpmcore.so.14), so calamares dies at startup
# with "libkpmcore.so.13: cannot open shared object file".
# The repo only carries the current kpmcore package, so there's nothing to
# pin back to — compile the matching KPMCore from upstream at build time and
# ship its runtime files in the live rootfs.
#
# WHAT GETS STAGED (into the profile's airootfs overlay, which mkarchiso
# copies into the ISO):
#   usr/lib/libkpmcore.so.26.08.0 + libkpmcore.so.13 symlink
#   usr/lib/qt6/plugins/kpmcore/{pmdummy,pmsfdisk}backendplugin.so
#   usr/lib/libexec/kpmcore_externalcommand
#   the polkit action + dbus service/conf for that helper
# NOT staged: headers, cmake config, translations, the bare libkpmcore.so
# symlink — nothing on the ISO links against them at build time, and the
# bare symlink would collide if a current kpmcore package is ever pulled in
# again.
#
# Idempotent: re-running reuses the download and the staged library unless
# FORCE=1. Needs: cmake, extra-cmake-modules, qt6-base, kcoreaddons, ki18n,
# kwidgetsaddons, polkit-qt6, util-linux-libs (blkid), pkgconf, base-devel.
set -euo pipefail

KPMCORE_VERSION="26.08.0"
KPMCORE_URL="https://download.kde.org/stable/release-service/${KPMCORE_VERSION}/src/kpmcore-${KPMCORE_VERSION}.tar.xz"
KPMCORE_SHA256="3367f581294363fe450f0891518f7f07b7d0c6562c7348236d90008065f79e50"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE_DIR="${XDG_CACHE_HOME:-${HOME}/.cache}/acreetionos-server"
BUILD_DIR="${REPO_ROOT}/work/kpmcore-compat"
STAGE_PROFILE="${REPO_ROOT}/airootfs"
TARBALL="${CACHE_DIR}/kpmcore-${KPMCORE_VERSION}.tar.xz"

log()  { echo "[kpmcore-compat] $*"; }
die()  { echo "[kpmcore-compat] error: $*" >&2; exit 1; }

# Already staged from a previous build? Nothing to do.
if [[ "${FORCE:-0}" != "1" && -f "${STAGE_PROFILE}/usr/lib/libkpmcore.so.${KPMCORE_VERSION}" ]]; then
    log "already staged: airootfs/usr/lib/libkpmcore.so.${KPMCORE_VERSION}"
    exit 0
fi

# Build dependencies. extra-cmake-modules ships no pkg-config file, so check
# its CMake dir directly; the rest fail loudly enough in the cmake step.
for tool in cmake pkg-config g++ curl sha256sum; do
    command -v "${tool}" >/dev/null || die "'${tool}' is missing — install build deps: pacman -S --needed base-devel cmake extra-cmake-modules qt6-base kcoreaddons ki18n kwidgetsaddons polkit-qt6 util-linux-libs pkgconf"
done
[[ -d /usr/share/ECM/cmake ]] || die "extra-cmake-modules is missing — pacman -S --needed extra-cmake-modules"

# --- fetch (cached, checksum-pinned) -----------------------------------------
mkdir -p "${CACHE_DIR}"
if [[ ! -f "${TARBALL}" ]]; then
    log "fetching kpmcore ${KPMCORE_VERSION}"
    curl -fsSL -o "${TARBALL}.part" "${KPMCORE_URL}"
    mv -f "${TARBALL}.part" "${TARBALL}"
fi
echo "${KPMCORE_SHA256}  ${TARBALL}" | sha256sum -c --quiet - \
    || die "checksum mismatch on ${TARBALL} (delete it and rebuild)"

# --- build --------------------------------------------------------------------
mkdir -p "${BUILD_DIR}"
if [[ ! -d "${BUILD_DIR}/src/kpmcore-${KPMCORE_VERSION}" ]]; then
    tar -xJf "${TARBALL}" -C "${BUILD_DIR}" --one-top-level=src
fi

rm -rf "${BUILD_DIR}/build" "${BUILD_DIR}/stage"
log "configuring kpmcore ${KPMCORE_VERSION}"
cmake -S "${BUILD_DIR}/src/kpmcore-${KPMCORE_VERSION}" -B "${BUILD_DIR}/build" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF >/dev/null

log "building kpmcore ${KPMCORE_VERSION} (this takes a minute or two)"
cmake --build "${BUILD_DIR}/build" -j"$(nproc)" >/dev/null

DESTDIR="${BUILD_DIR}/stage" cmake --install "${BUILD_DIR}/build" >/dev/null
[[ -f "${BUILD_DIR}/stage/usr/lib/libkpmcore.so.${KPMCORE_VERSION}" ]] \
    || die "build finished but libkpmcore.so.${KPMCORE_VERSION} was not installed"

# --- stage the runtime files into the ISO profile -----------------------------
log "staging into airootfs"
install -Dm755 "${BUILD_DIR}/stage/usr/lib/libkpmcore.so.${KPMCORE_VERSION}" \
    "${STAGE_PROFILE}/usr/lib/libkpmcore.so.${KPMCORE_VERSION}"
ln -sfn "libkpmcore.so.${KPMCORE_VERSION}" "${STAGE_PROFILE}/usr/lib/libkpmcore.so.13"

install -dm755 "${STAGE_PROFILE}/usr/lib/qt6/plugins/kpmcore"
install -Dm755 "${BUILD_DIR}/stage/usr/lib/qt6/plugins/kpmcore/"*.so \
    "${STAGE_PROFILE}/usr/lib/qt6/plugins/kpmcore/"

install -Dm755 "${BUILD_DIR}/stage/usr/lib/libexec/kpmcore_externalcommand" \
    "${STAGE_PROFILE}/usr/lib/libexec/kpmcore_externalcommand"

install -Dm644 "${BUILD_DIR}/stage/usr/share/polkit-1/actions/org.kde.kpmcore.externalcommand.policy" \
    "${STAGE_PROFILE}/usr/share/polkit-1/actions/org.kde.kpmcore.externalcommand.policy"
install -Dm644 "${BUILD_DIR}/stage/usr/share/dbus-1/system-services/org.kde.kpmcore.helperinterface.service" \
    "${STAGE_PROFILE}/usr/share/dbus-1/system-services/org.kde.kpmcore.helperinterface.service"
install -Dm644 "${BUILD_DIR}/stage/usr/share/dbus-1/system.d/org.kde.kpmcore.helperinterface.conf" \
    "${STAGE_PROFILE}/usr/share/dbus-1/system.d/org.kde.kpmcore.helperinterface.conf"

log "done: libkpmcore.so.13 -> libkpmcore.so.${KPMCORE_VERSION}"
