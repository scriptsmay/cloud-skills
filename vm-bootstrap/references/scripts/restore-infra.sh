#!/bin/bash
# restore-infra.sh — rebuild the systemd units under /etc from the .bak copies kept in a directory that
# survives a wholesale VM replacement (which wipes /etc). Idempotent: does nothing when everything is in place.
#
# Output contract for the watchdog cron:
#   "OK: ..."        -> nothing needed, stay silent
#   "RESTORED: ..."  -> something was rebuilt and every selected unit is now healthy, worth reporting
#   "WARN: ..."      -> at least one selected unit could not be restored or started; ALWAYS report this
# A unit that cannot start is reported as WARN even when its unit file is already in place.
set -u

# Directory that survives a wholesale VM replacement (absolute path); every .bak below is relative to it.
# This is the ONE value that differs per machine. Set it here, or export it from the watchdog that calls this
# script. It is deliberately not guessed: the login user's $HOME is not always preserved by a rebuild, and a
# watchdog running as root would otherwise resolve ~ to /root.
PERSIST_HOME="${PERSIST_HOME:-}"          # e.g. /home/<user>  <- the directory that survives a rebuild
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"

changed=()      # unit files rewritten from their .bak
actions=()      # everything this run changed
failures=()     # anything that could not be restored, enabled or started (makes the run report WARN)

restore_unit() { # $1 = unit name, $2 = .bak path
    local unit="$1"
    local bak="$2"
    local target="$UNIT_DIR/$unit"
    if [[ ! -f "$target" ]] || ! cmp -s "$target" "$bak"; then
        if [[ ! -f "$bak" ]]; then
            failures+=("missing backup for $unit ($bak)")
        elif cp "$bak" "$target" 2>/dev/null; then
            changed+=("$unit")
            actions+=("restored $unit from backup")
        else
            failures+=("cannot copy $bak to $target")
        fi
    fi
}

# Selected units: "<unit>|<path of its .bak, relative to PERSIST_HOME>". The list is a historical baseline:
# keep only the services that were selected for this machine and remove the rest together with their .bak files.
#   SERVICES  long-running services -> restored, enabled and started until active
#   TIMERS    timers                -> restored, enabled and started until active
#   ONESHOTS  timer-triggered       -> restored and enabled only (inactive between triggers is normal)
# To drop a service delete its line and remove its .bak file; to add one, add a line and put its .bak in place.
# Keep the "#" line inside each list: an empty list must still be valid bash.
SERVICES=(
    #
    "komari-agent.service|.komari/komari-agent.service.bak"
    "frp-relay.service|.frp/frp-relay.service.bak"
    "frpc.service|.frp/frpc.service.bak"
    "demo-site.service|workspace/demo-site.service.bak"
    "hermes-gateway.service|.hermes/hermes-gateway.service.bak"
)
TIMERS=(
    #
    "kuma-push.timer|bin/kuma-push.timer.bak"
    "ops-collect.timer|workspace/ops-collect.timer.bak"
)
ONESHOTS=(
    #
    "kuma-push.service|bin/kuma-push.service.bak"
    "ops-collect.service|workspace/ops-collect.service.bak"
)

ensure_enabled() { # $1 = unit
    systemctl is-enabled -q "$1" 2>/dev/null && return 0
    if systemctl enable -q "$1" 2>/dev/null; then
        actions+=("enabled $1")
    else
        failures+=("cannot enable $1")
    fi
}

ensure_active() { # $1 = unit
    systemctl is-active -q "$1" 2>/dev/null && return 0
    systemctl start -q "$1" 2>/dev/null
    if systemctl is-active -q "$1" 2>/dev/null; then
        actions+=("started $1")
    else
        failures+=("$1 did not start")
    fi
}

if [[ -z "$PERSIST_HOME" || ! -d "$PERSIST_HOME" ]]; then
    echo "WARN: PERSIST_HOME is not set to an existing directory (got: '${PERSIST_HOME:-<empty>}'); set it to the directory that survives a rebuild"
    exit 1
fi

# Expansion is guarded by element counts: with "set -u", bash < 4.4 treats an empty array as unbound.
UNITS=()
for list in SERVICES TIMERS ONESHOTS; do
    eval 'n=${#'"$list"'[@]}'
    for ((i = 0; i < n; i++)); do
        eval 'UNITS+=("${'"$list"'[$i]}")'
    done
done
for entry in "${UNITS[@]:+"${UNITS[@]}"}"; do
    restore_unit "${entry%%|*}" "$PERSIST_HOME/${entry#*|}"
done

if ((${#changed[@]} > 0)); then
    systemctl daemon-reload
    actions+=("daemon-reload")
fi

run_list() { # $1 = list name, $2... = function to call for each unit
    local list="$1"; shift
    eval 'n=${#'"$list"'[@]}'
    for ((i = 0; i < n; i++)); do
        eval 'unit="${'"$list"'[$i]%%|*}"'
        for fn in "$@"; do "$fn" "$unit"; done
    done
}
run_list SERVICES ensure_enabled ensure_active
run_list TIMERS   ensure_enabled ensure_active
run_list ONESHOTS ensure_enabled

# dead apt mirror fix (recurs after every rebuild). Optional: set DEAD_APT_MIRROR to the mirror host to drop,
# APT_SOURCES_FILE to the file it lives in. Nothing happens when the mirror is not found there.
SRC="${APT_SOURCES_FILE:-/etc/apt/sources.list.d/ubuntu.sources}"
MIRROR="${DEAD_APT_MIRROR:-mirror.cogentco.com}"
if [[ -n "$MIRROR" && -f "$SRC" ]] && grep -q "$MIRROR" "$SRC"; then
    [[ -f "$SRC.bak" ]] || cp "$SRC" "$SRC.bak"
    sed -i "\|$MIRROR|d" "$SRC"
    actions+=("removed dead mirror $MIRROR from apt sources")
fi

# --- summary (the watchdog parses the first word) ---
if ((${#failures[@]} > 0)); then
    echo "WARN: $(IFS='; '; echo "${failures[*]}")"
elif ((${#actions[@]} == 0)); then
    echo "OK: all ${#UNITS[@]} units present and correct, services active"
else
    echo "RESTORED: $(IFS='; '; echo "${actions[*]}")"
fi
