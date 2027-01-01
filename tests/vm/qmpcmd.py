#!/usr/bin/env python3
"""Tiny QMP client for tests/vm/test-iso.sh — no external deps.

Usage: qmpcmd.py <socket> <command> [key=value ...]
Sends {"execute": <command>, "arguments": {...}} and prints the JSON reply.
"""
import json
import socket
import sys


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    path, command = sys.argv[1], sys.argv[2]
    args = {}
    for kv in sys.argv[3:]:
        k, _, v = kv.partition("=")
        args[k] = v

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(path)
    f = sock.makefile("rwb", buffering=0)

    def send(obj):
        f.write((json.dumps(obj) + "\n").encode())

    def recv():
        line = f.readline()
        if not line:
            raise SystemExit("qmp: connection closed")
        return json.loads(line)

    recv()  # greeting
    send({"execute": "qmp_capabilities"})
    recv()
    send({"execute": command, "arguments": args})
    while True:
        reply = recv()
        if "event" in reply:
            continue
        print(json.dumps(reply))
        return


if __name__ == "__main__":
    main()
