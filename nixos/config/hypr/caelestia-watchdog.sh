#!/usr/bin/env bash
# Started by hyprland.lua at login: keeps the Caelestia shell alive.
# Every few seconds, if the shell isn't running and at least one screen is
# connected, start it again. Backs off if it keeps dying right after a start,
# and exits when this Hyprland session ends. Single instance (flock).
# After a restart it locks the screen again: the shell has been dying right
# as the idle lock starts, and with misc.allow_session_lock_restore (in
# hyprland.lua) the new shell takes over that lock; locking is also the safe
# default whenever we can't tell whether the session was locked.
# Shell stderr (where Wayland protocol errors go) is appended to
# $XDG_RUNTIME_DIR/caelestia-shell.log.
#
# To stop Caelestia on purpose without it coming back:
#   pkill -f caelestia-watchdog.sh; caelestia shell -k

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/caelestia-watchdog.lock"
flock -n 9 || exit 0

sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock"
delay=5

running() { pgrep -u "$USER" -f 'share/caelestia-shell' >/dev/null; }
has_screen() { hyprctl monitors 2>/dev/null | grep -q '^Monitor'; }

while [[ -S "$sock" ]]; do
    if ! running && has_screen; then
        sleep 2                      # let a dying instance / replugged screens settle
        if ! running && has_screen; then
            logger -t caelestia-watchdog "Caelestia shell not running, restarting"
            echo "=== $(date '+%F %T') watchdog restart ===" >>"$XDG_RUNTIME_DIR/caelestia-shell.log"
            setsid -f caelestia-shell -n >>"$XDG_RUNTIME_DIR/caelestia-shell.log" 2>&1 </dev/null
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
