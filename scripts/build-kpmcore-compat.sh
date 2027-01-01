#!/usr/bin/env bash
# Build the KPMCore release whose soname matches the calamares package, so the
# live rootfs has the libkpmcore.so.N that calamares was linked against.
#
# WHY THIS EXISTS
# The calamares package in the personal repo is linked against the
# libkpmcore soname KPMCore had when it was built. KPMCore bumps that soname
# across release series (26.08 was libkpmcore.so.13, 26.12 is
# libkpmcore.so.14) while the repo only carries the current kpmcore package.
# When the two drift apart (e.g. calamares rebuilt against .so.13 but the
# repo kpmcore moved on to .so.14) calamares dies at startup with
# "libkpmcore.so.NN: cannot open shared object file". Pinning the old repo
# package isn't possible — compile the matching KPMCore from upstream at
# build time and ship its runtime files in the live rootfs.
#
# Nothing here is pinned by hand — the version tracks automatically:
#   1. read the calamares package out of the repo (pacman.conf in this repo)
#      and read its ELF NEEDED entry → libkpmcore.so.<N>
#   2. walk the KDE release-service releases newest→oldest, fetch each
#      kpmcore-$ver tarball (cached) and check its CMakeLists SOVERSION until
#      one says <N>
#   3. verify the tarball against KDE's published .sha256
# When calamares is rebuilt against a newer KPMCore, or KPMCore ships a new
# patch release in the same series, the next build picks it up on its own.
#
# WHAT GETS STAGED (into the profile's airootfs overlay, which mkarchiso
# copies into the ISO):
#   usr/lib/libkpmcore.so.<ver> + libkpmcore.so.<N> symlink
#   usr/lib/qt6/plugins/kpmcore/{pmdummy,pmsfdisk}backendplugin.so
#   usr/lib/libexec/kpmcore_externalcommand
#   the polkit action + dbus service/conf for that helper
# NOT staged: headers, cmake config, translations, the bare libkpmcore.so
# symlink — nothing on the ISO links against them at build time, and the
# bare symlink would collide if a current kpmcore package is pulled in again.
#
# Needs: cmake, extra-cmake-modules, qt6-base, kcoreaddons, ki18n,
# kwidgetsaddons, polkit-qt6, util-linux-libs (blkid), pkgconf, base-devel
# (binutils for readelf), bsdtar, curl.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACMAN_CONF="${REPO_ROOT}/pacman.conf"
KDE_RELEASES_URL="https://download.kde.org/stable/release-service/"
CACHE_DIR="${XDG_CACHE_HOME:-${HOME}/.cache}/acreetionos-server"
BUILD_DIR="${REPO_ROOT}/work/kpmcore-compat"
STAGE_PROFILE="${REPO_ROOT}/airootfs"
ARCH="$(uname -m)"

log()  { echo "[kpmcore-compat] $*"; }
die()  { echo "[kpmcore-compat] error: $*" >&2; exit 1; }

for tool in curl bsdtar readelf tar cmake pkg-config g++ sha256sum awk sed sort; do
    command -v "${tool}" >/dev/null || die "'${tool}' is missing — install build deps: pacman -S --needed base-devel cmake extra-cmake-modules qt6-base kcoreaddons ki18n kwidgetsaddons polkit-qt6 util-linux-libs pkgconf"
done
[[ -d /usr/share/ECM/cmake ]] || die "extra-cmake-modules is missing — pacman -S --needed extra-cmake-modules"

mkdir -p "${CACHE_DIR}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kpmcore-compat-XXXXXX")"
trap 'rm -rf "${TMP}"' EXIT

# --- 1. Which libkpmcore soname does the repo's calamares link against? -------
# No pacman needed (and no root): fetch each repo's sync DB from the servers
# in pacman.conf, read calamares' %FILENAME% out of the DB's desc entry, pull
# that package and readelf every ELF in it.
#
# The NEEDED entry is not on /usr/bin/calamares itself — it's on
# libcalamares.so.3.3 (libcalamaresui doesn't link it, the core library does),
# so scan all the ELF files in the package instead of guessing which one.
# This has to track the *repo's* calamares package, not an installed one:
# the installed calamares on a dev box can be a different build with the same
# version string.
#
# Note: repos in pacman.conf listed after the first match are skipped; the
# DB filename pacman expects is <section name>.db, so repo dirs whose index
# uses another name return 404 and just get skipped.
SONAME=""
while IFS=$'\t' read -r repo_name server_url; do
    server_url="${server_url//\$arch/${ARCH}}"
    server_url="${server_url%/}"
    db="${TMP}/${repo_name}.db"
    if ! curl -fsSL -o "${db}" "${server_url}/${repo_name}.db" 2>/dev/null; then
        log "repo ${repo_name}: no ${repo_name}.db at ${server_url}, skipped"
        continue
    fi
    entry="$(bsdtar -tf "${db}" | grep -E '^calamares-[0-9][^/]*/desc$' | head -n1 || true)"
    [[ -n "${entry}" ]] || continue
    filename="$(bsdtar -xOf "${db}" "${entry}" | awk '/^%FILENAME%$/{getline; gsub(/\r/, ""); print; exit}')"
    [[ -n "${filename}" ]] || die "calamares desc in ${repo_name} has no %FILENAME%"
    log "calamares package: ${repo_name}/${filename}"
    curl -fsSL -o "${TMP}/${filename}" "${server_url}/${filename}"
    mkdir -p "${TMP}/calamares-pkg"
    bsdtar -xf "${TMP}/${filename}" -C "${TMP}/calamares-pkg"
    SONAME="$(find "${TMP}/calamares-pkg" -type f -exec readelf -d {} + 2>/dev/null \
        | grep -oE 'libkpmcore\.so\.[0-9]+' | head -n1 || true)"
    [[ -n "${SONAME}" ]] || die "calamares in ${repo_name} does not link libkpmcore"
    break
done < <(awk '
    /^[[:space:]]*\[/ { gsub(/[][[:space:]]/, "", $0); section = $0; next }
    /^[[:space:]]*Server[[:space:]]*=/ {
        sub(/^[^=]*=[[:space:]]*/, ""); gsub(/[[:space:]]+$/, "");
        if (section != "") print section "\t" $0
    }' "${PACMAN_CONF}")
[[ -n "${SONAME}" ]] || die "no repo in ${PACMAN_CONF} carries a calamares package"
SONAME_NUM="${SONAME##*.}"
log "calamares links ${SONAME} (SOVERSION ${SONAME_NUM})"

# --- 2. Find the KPMCore release whose SOVERSION is that number ---------------
# Newest first, so patch releases within a series (26.08.3 vs 26.08.0) are
# preferred automatically.
KPM_VERSION=""
KPM_TARBALL=""
while read -r ver; do
    [[ -n "${ver}" ]] || continue
    tarball="${CACHE_DIR}/kpmcore-${ver}.tar.xz"
    if [[ ! -f "${tarball}" ]]; then
        if ! curl -fsSL -o "${tarball}.part" \
            "https://download.kde.org/stable/release-service/${ver}/src/kpmcore-${ver}.tar.xz" 2>/dev/null; then
            rm -f "${tarball}.part"
            continue   # this release has no kpmcore tarball
        fi
        mv -f "${tarball}.part" "${tarball}"
    fi
    soversion="$(tar -xJOf "${tarball}" "kpmcore-${ver}/CMakeLists.txt" 2>/dev/null \
        | awk 'match($0, /set\(SOVERSION "[0-9]+"\)/) { s = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", s); print s; exit }')"
    if [[ "${soversion}" == "${SONAME_NUM}" ]]; then
        KPM_VERSION="${ver}"
        KPM_TARBALL="${tarball}"
        break
    fi
    log "kpmcore ${ver} has SOVERSION ${soversion:-?} (want ${SONAME_NUM}) — older"
done < <(curl -fsSL "${KDE_RELEASES_URL}" \
    | grep -oE 'href="[0-9]+\.[0-9]+\.[0-9]+/"' | sed -E 's|href="||; s|/"||' | sort -Vu -r)

[[ -n "${KPM_VERSION}" ]] || die "no KPMCore release on ${KDE_RELEASES_URL} has SOVERSION ${SONAME_NUM}"
log "KPMCore ${KPM_VERSION} provides ${SONAME}"

# --- 3. Checksum from KDE's own .sha256 (no hash pinned in this repo) ---------
expected="$(curl -fsSL "https://download.kde.org/stable/release-service/${KPM_VERSION}/src/kpmcore-${KPM_VERSION}.tar.xz.sha256" \
    | awk '{print $1}')"
actual="$(sha256sum "${KPM_TARBALL}" | awk '{print $1}')"
[[ -n "${expected}" && "${expected}" == "${actual}" ]] \
    || die "checksum mismatch for kpmcore-${KPM_VERSION}.tar.xz (got ${actual}, KDE says ${expected})"

# --- 4. Already staged at this exact version? --------------------------------
if [[ "${FORCE:-0}" != "1" \
    && -f "${STAGE_PROFILE}/usr/lib/libkpmcore.so.${KPM_VERSION}" \
    && "$(readlink "${STAGE_PROFILE}/usr/lib/libkpmcore.so.${SONAME_NUM}" 2>/dev/null || true)" == "libkpmcore.so.${KPM_VERSION}" ]]; then
    log "already staged: libkpmcore.so.${KPM_VERSION} (${SONAME})"
    exit 0
fi

# --- 5. Build ----------------------------------------------------------------
mkdir -p "${BUILD_DIR}"
if [[ ! -d "${BUILD_DIR}/src/kpmcore-${KPM_VERSION}" ]]; then
    tar -xJf "${KPM_TARBALL}" -C "${BUILD_DIR}" --one-top-level=src
fi

rm -rf "${BUILD_DIR}/build" "${BUILD_DIR}/stage"
log "configuring KPMCore ${KPM_VERSION}"
cmake -S "${BUILD_DIR}/src/kpmcore-${KPM_VERSION}" -B "${BUILD_DIR}/build" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF >/dev/null

log "building KPMCore ${KPM_VERSION} (this takes a minute or two)"
cmake --build "${BUILD_DIR}/build" -j"$(nproc)" >/dev/null

DESTDIR="${BUILD_DIR}/stage" cmake --install "${BUILD_DIR}/build" >/dev/null
[[ -f "${BUILD_DIR}/stage/usr/lib/libkpmcore.so.${KPM_VERSION}" ]] \
    || die "build finished but libkpmcore.so.${KPM_VERSION} was not installed"

# --- 6. Stage the runtime files into the ISO profile --------------------------
log "staging into airootfs"
# Drop whatever previous version was staged so a version bump never leaves
# two libkpmcore so-files in the overlay.
rm -f "${STAGE_PROFILE}"/usr/lib/libkpmcore.so.*

install -Dm755 "${BUILD_DIR}/stage/usr/lib/libkpmcore.so.${KPM_VERSION}" \
    "${STAGE_PROFILE}/usr/lib/libkpmcore.so.${KPM_VERSION}"
ln -sfn "libkpmcore.so.${KPM_VERSION}" "${STAGE_PROFILE}/usr/lib/libkpmcore.so.${SONAME_NUM}"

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

log "done: ${SONAME} -> libkpmcore.so.${KPM_VERSION} (KPMCore ${KPM_VERSION})"
