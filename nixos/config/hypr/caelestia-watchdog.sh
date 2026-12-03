#!/usr/bin/env bash
# Started by hyprland.lua at login: keeps the Caelestia shell alive.
# Every few seconds, if the shell isn't running and at least one screen is
# connected, start it again. Backs off if it keeps dying right after a start,
# and exits when this Hyprland session ends. Single instance (flock).
# After a restart it locks the screen again: the shell has been dying right
# as the idle lock starts, and with misc.allow_session_lock_restore (in
# hyprland.lua) the new shell takes over that lock; locking is also the safe
# default whenever we can't tell whether the session was locked.
# Before each restart it checks that Hyprland really has that option on and
# reloads the config if not: on 2026-12-01 a git rewrite of hyprland.lua left
# Hyprland on a version without it, and every restarted shell died at re-lock.
# The shell starts without the lock's fd, so it and the apps it launches don't
# hold the lock after the watchdog is gone.
# Shell stderr (where Wayland protocol errors go) is appended to
# $XDG_RUNTIME_DIR/caelestia-shell.log.
#
# To stop Caelestia on purpose without it coming back:
#   pkill -f caelestia-watchdog.sh; caelestia shell -k

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/caelestia-watchdog.lock"
if ! flock -n 9; then
    # Up to v0.126.0 the shell (and every app or nmcli it started) inherited
    # this lock, so it can be held with no watchdog left: only a live one counts
    pgrep -u "$USER" -f '^bash .*caelestia-watchdog\.sh' | grep -vqx "$$" && exit 0
fi

sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock"
# Started from a TTY or a script, it may lack the Wayland socket name, and then
# every shell it starts dies at once ("Failed to create wl_display"): ask Hyprland
if [[ -z ${WAYLAND_DISPLAY:-} ]]; then
    WAYLAND_DISPLAY=$(hyprctl -j instances 2>/dev/null |
        grep -A3 "\"$HYPRLAND_INSTANCE_SIGNATURE\"" | sed -n 's/.*"wl_socket": "\(.*\)".*/\1/p')
    export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-1}"
fi
delay=5

running() { pgrep -u "$USER" -f 'share/caelestia-shell' >/dev/null; }
has_screen() { hyprctl monitors 2>/dev/null | grep -q '^Monitor'; }
ensure_lock_restore() {
    hyprctl -j getoption misc:allow_session_lock_restore 2>/dev/null | grep -q '"bool": true' && return
    logger -t caelestia-watchdog "allow_session_lock_restore is off, reloading the Hyprland config"
    hyprctl reload >/dev/null 2>&1
}

while [[ -S "$sock" ]]; do
    if ! running && has_screen; then
        sleep 2                      # let a dying instance / replugged screens settle
        if ! running && has_screen; then
            logger -t caelestia-watchdog "Caelestia shell not running, restarting"
            ensure_lock_restore
            echo "=== $(date '+%F %T') watchdog restart ===" >>"$XDG_RUNTIME_DIR/caelestia-shell.log"
            setsid -f caelestia-shell -n 9>&- >>"$XDG_RUNTIME_DIR/caelestia-shell.log" 2>&1 </dev/null
            sleep 10
            if running; then
                delay=5
                timeout 5 caelestia shell lock lock >/dev/null 2>&1
                systemctl --user restart --no-block xdg-desktop-portal-gtk.service polkit-agent.service
            else
                delay=$(( delay < 60 ? delay * 2 : 60 ))   # crash loop: back off
            fi
        fi
    fi
    sleep "$delay"
done
