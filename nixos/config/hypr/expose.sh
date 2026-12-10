#!/usr/bin/env bash
# Exposé (CTRL + up): talks to its Quickshell instance (config in
# ~/.config/hypr/expose/), starting it first if it isn't running — at login,
# or after a KVM switch took every screen away and it exited.
#   expose.sh           start it if needed (login, screen back)
#   expose.sh toggle    show / hide (also open, close)
DIR="$HOME/.config/hypr/expose"
LOG="${XDG_RUNTIME_DIR:-/tmp}/expose.log"

running() { quickshell ipc -p "$DIR" show >/dev/null 2>&1; }

if ! running; then
    setsid -f quickshell -p "$DIR" -n >>"$LOG" 2>&1
    for _ in $(seq 50); do running && break; sleep 0.1; done
fi
[ -n "$1" ] && quickshell ipc -p "$DIR" call expose "$1"
