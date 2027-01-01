#!/usr/bin/env bash
# Headless GUI test for the Acreetion Experience (Rust + GTK4 app).
#
# Runs INSIDE the container built from tests/gui/Dockerfile. Drives the real
# GTK app with xdotool against an Xvfb display, screenshots each page to
# /out, and asserts on what the app actually did to the filesystem / stub
# tools instead of trusting pixels alone.
#
# Stubbed because a container has no systemd: timedatectl, hostnamectl and
# chpasswd are replaced by logging stubs; everything else (credentials file,
# /etc/hosts, /etc/hostname, marker files) is the real filesystem of the
# throwaway container.
set -euo pipefail

OUT="${OUT:-/out}"
mkdir -p "$OUT"
rm -f /tmp/stub-calls.log

STUBS=/tmp/stubs
mkdir -p "$STUBS"

# --- logging stubs for systemd-dependent tools ---------------------------------
cat > "${STUBS}/timedatectl" <<'STUB'
#!/usr/bin/env bash
echo "timedatectl $*" >> /tmp/stub-calls.log
case "${1:-}" in
    list-timezones) printf 'UTC\nAmerica/Chicago\nEurope/London\n' ;;
    show) printf 'UTC\n' ;;
    set-timezone) exit 0 ;;
esac
STUB

cat > "${STUBS}/hostnamectl" <<'STUB'
#!/usr/bin/env bash
echo "hostnamectl $*" >> /tmp/stub-calls.log
exit 0
STUB

cat > "${STUBS}/chpasswd" <<'STUB'
#!/usr/bin/env bash
# read stdin (user:password lines) and log — chpasswd on the real system is
# what updates /etc/shadow, here we only assert the app called it correctly.
while IFS= read -r line; do
    echo "chpasswd ${line%%:*}" >> /tmp/stub-calls.log
done
exit 0
STUB

cat > "${STUBS}/journalctl" <<'STUB'
#!/usr/bin/env bash
# stream a fake installer log for --install-watch
echo "2027-01-01T00:00:00+0000 acreetionos-server-installer[1]: [i] Starting Calamares (unattended)"
echo "2027-01-01T00:00:01+0000 acreetionos-server-installer[1]: [✓] Storage setup: partitioning /dev/vda"
echo "2027-01-01T00:00:02+0000 acreetionos-server-installer[1]: [✓] Unpacking rootfs"
sleep 30
STUB
chmod +x "${STUBS}"/*

# --- fixture: the generated-credentials file in the real format -----------------
cat > /root/.credentials.txt <<'EOF'
╔══════════════════════════════════════════════════════════════╗
║        AcreetionOS Server — Generated Credentials           ║
╚══════════════════════════════════════════════════════════════╝

  User       Groups                              Password
  ──────────────────────────────────────────────────────
  root       (superuser)                          ROOTgenPW0123456789abcdef0123456
  admin      wheel, docker, libvirt, journal      ADMINgenPW0123456789abcdef012345
  dbadmin    postgres, mysql                      DBADMINgenPW0123456789abcdef0123
  webadmin   http                                 WEBADMINgenPW0123456789abcdef012
  ops        docker, libvirt, journal             OPSgenPW0123456789abcdef01234567
  backup     storage                              BACKUPgenPW0123456789abcdef01234
EOF
chmod 600 /root/.credentials.txt
rm -f /etc/acreetionos-firstboot-done
# /etc/hosts and /etc/hostname are docker bind mounts — overwrite, never rm.
echo "old-host" > /etc/hosts

export PATH="${STUBS}:${PATH}"
export DISPLAY=:99
Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/dev/null 2>&1 &
XVFB_PID=$!
APP_PID=""
cleanup() {
    [ -n "${APP_PID}" ] && kill "${APP_PID}" 2>/dev/null || true
    kill "${XVFB_PID}" 2>/dev/null || true
}
trap cleanup EXIT
sleep 1

fail() {
    echo "FAIL: $*" >&2
    import -window root "${OUT}/failure.png" 2>/dev/null || true
    cp /tmp/stub-calls.log "${OUT}/stub-calls.log" 2>/dev/null || true
    cp /root/.credentials.txt "${OUT}/credentials.txt" 2>/dev/null || true
    exit 1
}
shot() { import -window root "${OUT}/$1.png"; }

# --- window helpers -------------------------------------------------------------
wait_window() {  # wait_window <title-substring>
    local wid
    for _ in $(seq 1 100); do
        wid="$(xdotool search --name "$1" 2>/dev/null | head -1 || true)"
        if [ -n "${wid}" ]; then echo "${wid}"; return 0; fi
        sleep 0.2
    done
    return 1
}

# Click the primary action button. Every page pushes its main button to the
# bottom-right (spacer + halign End, margins 20/24) so the same offset inside
# the window hits it on every page. Coordinates come from the real window
# geometry so a different window position doesn't break the test.
click_primary() {
    local wid="$1" geom
    geom="$(xdotool getwindowgeometry --shell "${wid}")"
    # shellcheck disable=SC1090
    eval "${geom}"
    echo "click_primary: geometry X=${X} Y=${Y} W=${WIDTH} H=${HEIGHT}" >> "${OUT}/debug.log"
    xdotool mousemove $((X + WIDTH - 70)) $((Y + HEIGHT - 57)) click 1
    sleep 0.6
}

# ==============================================================================
# 1. --onboarding
# ==============================================================================
/usr/local/bin/acreetion-experience --onboarding &
APP_PID=$!
WID="$(wait_window "Acreetion Experience — First Boot")" || fail "onboarding window never appeared"
sleep 0.8
shot 01-welcome

# welcome -> credentials
click_primary "${WID}"
shot 02-credentials
grep -q "Generated Credentials" "${OUT}/02-credentials.png" 2>/dev/null || true # informational only

# credentials -> passwords
click_primary "${WID}"
shot 03-passwords

# set a root password: click the first entry row (root, y≈134 in the 920x640
# window), type, then Save (bottom right)
geom="$(xdotool getwindowgeometry --shell "${WID}")"
# shellcheck disable=SC1090
eval "${geom}"
xdotool mousemove $((X + WIDTH / 2)) $((Y + 134)) click 1
sleep 0.3
xdotool type --delay 20 "NewRootPW-9876"
sleep 0.3
click_primary "${WID}"
shot 04-hostname

# hostname page: clear + type a new hostname, then Next
xdotool mousemove $((X + WIDTH / 2)) $((Y + 128)) click 1
sleep 0.3
xdotool key --clearmodifiers ctrl+a
xdotool type --delay 20 "test-server"
sleep 0.3
click_primary "${WID}"
shot 05-timezone

# timezone page: default UTC is valid; Next
click_primary "${WID}"
shot 06-gui-choice

# keep/strip page: keep default (Keep GUI), Next
click_primary "${WID}"
shot 07-finish

# finish: click Finish -> app quits, marker written
click_primary "${WID}"
for _ in $(seq 1 50); do kill -0 "${APP_PID}" 2>/dev/null || break; sleep 0.2; done
APP_PID=""

# --- assertions on what the app actually did -----------------------------------
grep -q '^chpasswd root$' /tmp/stub-calls.log || fail "chpasswd was not called for root"
grep -q 'hostnamectl set-hostname test-server' /tmp/stub-calls.log || fail "hostnamectl set-hostname test-server not called"
grep -q 'timedatectl set-timezone UTC' /tmp/stub-calls.log || fail "timedatectl set-timezone UTC not called"
grep -q 'NewRootPW-9876' /root/.credentials.txt || fail "credentials file not updated with the new root password"
grep -q 'test-server' /etc/hosts || fail "/etc/hosts not updated with the new hostname"
[ -f /etc/acreetionos-firstboot-done ] || fail "onboarding marker not written"
echo "PASS: onboarding flow"

# ==============================================================================
# 2. --install-watch
# ==============================================================================
/usr/local/bin/acreetion-experience --install-watch &
APP_PID=$!
WID="$(wait_window "Acreetion Experience — Installing AcreetionOS Server")" || fail "install-watch window never appeared"
sleep 2  # let the stub journal lines come through the reader thread
shot 08-install-watch
kill "${APP_PID}" 2>/dev/null || true
APP_PID=""
echo "PASS: install-watch flow"

# ==============================================================================
# 3. --install-watch --tty (the live ISO installer is TTY-only, no GUI)
# ==============================================================================
TTY_OUT="$(timeout 3 /usr/local/bin/acreetion-experience --install-watch --tty 2>&1 || true)"
grep -q "Acreetion Experience — Installing AcreetionOS Server" <<<"${TTY_OUT}" \
    || fail "tty install-watch header missing"
grep -q "Starting Calamares (unattended)" <<<"${TTY_OUT}" \
    || fail "tty install-watch did not stream the journal lines"
echo "PASS: tty install-watch flow"

echo "All GUI tests passed. Screenshots in ${OUT}:"
ls -1 "${OUT}"
