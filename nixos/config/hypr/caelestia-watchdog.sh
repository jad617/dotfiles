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
# It also restarts the shell after the screens change (KVM switch, a screen
# coming back from the NVIDIA fallback EDID): the running shell keeps windows
# on outputs that are gone ("attempted to use dangling screen object") and
# parts of a screen stop taking clicks (2026-12-09, Chrome's tab bar on DP-1).
# It waits until no screen has been added/removed for $settle s, and re-locks
# only if the session was locked.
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
settle=8
stamp="$XDG_RUNTIME_DIR/caelestia-monitors-changed"
rm -f "$stamp"

running() { pgrep -u "$USER" -f 'share/caelestia-shell' >/dev/null; }
has_screen() { hyprctl monitors 2>/dev/null | grep -q '^Monitor'; }
ensure_lock_restore() {
    hyprctl -j getoption misc:allow_session_lock_restore 2>/dev/null | grep -q '"bool": true' && return
    logger -t caelestia-watchdog "allow_session_lock_restore is off, reloading the Hyprland config"
    hyprctl reload >/dev/null 2>&1
}
shell_age() {   # seconds since the shell started (huge if not running)
    local pid; pid=$(pgrep -u "$USER" -of 'share/caelestia-shell') || { echo 999999; return; }
    ps -o etimes= -p "$pid" | tr -d ' '
}
start_shell() { setsid -f caelestia-shell -n 9>&- >>"$XDG_RUNTIME_DIR/caelestia-shell.log" 2>&1 </dev/null; }

# Hyprland event socket: note the time of every screen added/removed
watch_monitors() {
    nc -dU "$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock" 2>/dev/null |
        while IFS= read -r ev; do
            case $ev in monitoradded*|monitorremoved*) date +%s >"$stamp" ;; esac
        done
}
watch_monitors 9>&- &
listener=$!
trap 'kill "$listener" 2>/dev/null; pkill -P "$listener" 2>/dev/null' EXIT

# Screens changed and settled, the shell is older than the change: restart it
restart_after_monitor_change() {
    [[ -f $stamp ]] || return
    local changed now; changed=$(<"$stamp"); now=$(date +%s)
    (( now - changed >= settle )) || return
    rm -f "$stamp"
    running && has_screen || return               # the normal restart path handles the rest
    (( $(shell_age) > now - changed )) || return  # already started after the change
    local locked; locked=$(timeout 5 caelestia shell lock isLocked 2>/dev/null)
    logger -t caelestia-watchdog "screens changed, restarting Caelestia shell (locked: ${locked:-unknown})"
    echo "=== $(date '+%F %T') watchdog restart after screen change ===" >>"$XDG_RUNTIME_DIR/caelestia-shell.log"
    ensure_lock_restore
    timeout 10 caelestia shell -k >/dev/null 2>&1
    sleep 2
    start_shell
    sleep 10
    if running; then
        # unknown counts as locked: the safe default
        [[ ${locked,,} == false ]] || timeout 5 caelestia shell lock lock >/dev/null 2>&1
        systemctl --user restart --no-block xdg-desktop-portal-gtk.service polkit-agent.service
    fi
}

while [[ -S "$sock" ]]; do
    restart_after_monitor_change
    if ! running && has_screen; then
        sleep 2                      # let a dying instance / replugged screens settle
        if ! running && has_screen; then
            logger -t caelestia-watchdog "Caelestia shell not running, restarting"
            ensure_lock_restore
            echo "=== $(date '+%F %T') watchdog restart ===" >>"$XDG_RUNTIME_DIR/caelestia-shell.log"
            start_shell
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
