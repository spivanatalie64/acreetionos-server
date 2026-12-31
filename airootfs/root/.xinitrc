#!/bin/sh
# X session for the live installer screen (tty1) — started by
# acreetionos-server-display via startx while the unattended install runs.
#
# The point is to *watch* the install: a minimal window manager (openbox)
# with a gnome-terminal showing the live installer log. gnome-terminal is a
# GApplication and wants a session bus, so wrap the session in
# dbus-run-session when it's available.
if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- /usr/local/bin/acreetionos-server-installer-session
fi
exec /usr/local/bin/acreetionos-server-installer-session
