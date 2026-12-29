#!/usr/bin/env bash
#
# Adds the two recurring Slam sessions: the zone Slam on the 3rd Wednesday of the
# month and the Lab' on the 2nd Sunday. Dates that already passed this month roll
# over to next month instead of being added in the past.

set -uo pipefail

### Desktop app ###############################################################
# The CLI talks to the local API server of the desktop app, at the host and port
# from ~/.config/marvin-cli.json (localhost:12082 by default). Checking that
# server is more accurate than pinging the internet — and cheaper.

# Empty means: ask the marvin CLI's own configuration.
: "${marvinServerUrl:=}"
# Launcher for the desktop app.
: "${marvinAppCommand:=amazingmarvin}"
# Seconds to wait for the API server when the app is already open.
: "${marvinServerGrace:=3}"
# Seconds to wait for the app to come up after launching it.
: "${marvinStartupTimeout:=30}"
# Set to 0 to never launch the app.
: "${marvinAutoStart:=1}"

# Every task actually added earns time on the `timer` balance (timer.sh: the
# entertainment allowance you have to recharge by hand). Seconds per added
# task; 0 turns the credit off.
: "${timerAddSeconds:=60}"
# The command used for that credit: `timer add-seconds N`.
: "${timerAddCommand:=timer}"

# "host:port" the CLI would talk to: $marvinServerUrl, or its config file.
marvin_server_address() {
    if [[ -n $marvinServerUrl ]]; then
        local rest=${marvinServerUrl#*://}
        printf '%s\n' "${rest%%/*}"
        return 0
    fi
    python3 - <<'PYEOF'
import json
import os
config_dir = os.environ.get("XDG_CONFIG_HOME") or os.path.join(
    os.environ.get("HOME", ""), ".config")
try:
    with open(os.path.join(config_dir, "marvin-cli.json"), encoding="utf-8") as fh:
        config = json.load(fh)
except Exception:
    config = {}
host = str(config.get("host") or "localhost").strip('"')
try:
    port = int(str(config.get("port") or 12082).strip('"'))
except ValueError:
    port = 12082
print("%s:%s" % (host, port))
PYEOF
}

# True when something accepts a connection on that address. Python tries every
# address a hostname resolves to, so "localhost" works whether the app bound to
# 127.0.0.1 or to ::1 — a plain /dev/tcp/127.0.0.1 probe did not.
marvin_server_up() {
    local address
    address=$(marvin_server_address) || return 1
    [[ -n $address ]] || return 1

    python3 - "$address" <<'PYEOF' 2>/dev/null
import socket
import sys
host, _, port = sys.argv[1].rpartition(":")
host = host.strip("[]") or "localhost"
try:
    socket.create_connection((host, int(port)), timeout=2).close()
except (OSError, ValueError):
    sys.exit(1)
PYEOF
}

# The app can be open with its API server disabled, so ask the process list too.
# The process *name* is matched, not the command line: `pgrep -f` also matches
# any shell, editor or terminal that merely mentions the app.
marvin_app_running() {
    local name
    name=$(basename -- "$marvinAppCommand")
    name=${name%.AppImage}
    pgrep -i -x -- "$name" >/dev/null 2>&1
}

# Makes sure the desktop app answers, launching it if it is not running.
# Advisory only: it never aborts the run, because the CLI falls back to the
# public API and `marvin add` is the real test.
ensure_marvin_running() {
    marvin_server_up && return 0

    local address
    address=$(marvin_server_address)

    if marvin_app_running; then
        # Open, but the local API server is off or still starting (the app can
        # take up to a minute after it is enabled).
        printf 'Marvin is open, waiting for its local API server on %s...\n' \
            "$address" >&2
        local waited=0
        while (( waited < marvinServerGrace )); do
            sleep 1
            waited=$(( waited + 1 ))
            marvin_server_up && return 0
        done
        printf 'The local API server is not answering on %s.\n' "$address" >&2
        printf '  Enable it in the app: Features -> API -> local API server.\n' >&2
        printf '  Continuing anyway; the CLI falls back to the public API.\n' >&2
        return 0
    fi

    if [[ $marvinAutoStart != 1 ]]; then
        printf 'Marvin does not look running (%s); continuing anyway.\n' \
            "$address" >&2
        return 0
    fi
    if ! command -v "$marvinAppCommand" >/dev/null 2>&1; then
        printf '%s: command not found (is the Marvin desktop app installed?).\n' \
            "$marvinAppCommand" >&2
        printf '  Continuing anyway.\n' >&2
        return 0
    fi

    printf 'Amazing Marvin is not running, starting it...\n' >&2
    if command -v setsid >/dev/null 2>&1; then
        setsid "$marvinAppCommand" >/dev/null 2>&1 &
    else
        nohup "$marvinAppCommand" >/dev/null 2>&1 &
    fi

    local waited=0
    while (( waited < marvinStartupTimeout )); do
        sleep 1
        waited=$(( waited + 1 ))
        if marvin_server_up; then
            printf 'Marvin is up.\n' >&2
            return 0
        fi
    done

    printf 'Marvin did not answer on %s after %ss; continuing anyway.\n' \
        "$address" "$marvinStartupTimeout" >&2
    return 0
}

# Weekday number as used by `date +%u` (Monday = 1 .. Sunday = 7). Spelled out
# so the result does not depend on the locale or on date's fuzzy parsing, which
# is what `date -d "Sun,Mon,Tue,..." --date="$day_name"` was doing.
weekday_number() {
    case ${1,,} in
        mon | monday) printf '1\n' ;;
        tue | tuesday) printf '2\n' ;;
        wed | wednesday) printf '3\n' ;;
        thu | thursday) printf '4\n' ;;
        fri | friday) printf '5\n' ;;
        sat | saturday) printf '6\n' ;;
        sun | sunday) printf '7\n' ;;
        *) return 1 ;;
    esac
}

# nth_weekday_in_month <n> <weekday> <YYYY-MM> — the n-th weekday of that month.
nth_weekday_in_month() {
    local n=$1 weekday=$2 month=$3
    local want first_dow offset

    want=$(weekday_number "$weekday") || return 1
    first_dow=$(date -d "$month-01" +%u) || return 1
    # Days from the 1st to the first matching weekday, then (n-1) whole weeks.
    offset=$(( (want - first_dow + 7) % 7 + (n - 1) * 7 ))

    date -d "$month-01 +$offset days" +%Y-%m-%d
}

# nth_weekday <n> <weekday> — the n-th weekday of the current month, rolled
# forward to the next month while that date is already in the past.
nth_weekday() {
    local n=$1 weekday=$2
    local today month candidate

    today=$(date +%Y-%m-%d)
    month=$(date +%Y-%m)

    for _ in 1 2 3; do
        candidate=$(nth_weekday_in_month "$n" "$weekday" "$month") || return 1
        if [[ ! $candidate < $today ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
        month=$(date -d "$month-01 +1 month" +%Y-%m) || return 1
    done
    return 1
}

### Timer #####################################################################
# `timer add-seconds N` recharges the entertainment balance of timer.sh (it
# stops its daemon, edits the balance and restarts it if it was running).
# Never fatal: a missing or broken timer must not fail the run.

timerWarned=0

# Returns 0 when the balance was credited, 1 when the credit is off or failed.
credit_timer() {
    [[ $timerAddSeconds =~ ^[1-9][0-9]*$ ]] || return 1
    if ! command -v "$timerAddCommand" >/dev/null 2>&1; then
        if (( ! timerWarned )); then
            printf '%s: command not found; no %ss credit per added task.\n' \
                "$timerAddCommand" "$timerAddSeconds" >&2
        fi
        timerWarned=1
        return 1
    fi
    if "$timerAddCommand" add-seconds "$timerAddSeconds" >/dev/null 2>&1; then
        return 0
    fi
    (( timerWarned )) && return 1
    timerWarned=1
    printf 'timer: could not credit %ss (%s add-seconds %s); continuing.\n' \
        "$timerAddSeconds" "$timerAddCommand" "$timerAddSeconds" >&2
    return 1
}

main() {
    local zone lab

    zone=$(nth_weekday 3 Wednesday) || { printf 'Could not compute the zone Slam date.\n' >&2; return 1; }
    lab=$(nth_weekday 2 Sunday) || { printf "Could not compute the Lab' date.\n" >&2; return 1; }

    ensure_marvin_running

    local failed=0 credits=0
    if marvin add "Aller à la zone Slam #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$zone"; then
        credit_timer && credits=$(( credits + 1 ))
    else
        printf 'Failed to add the zone Slam task.\n' >&2
        failed=1
    fi
    if marvin add "Aller au Lab' #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$lab"; then
        credit_timer && credits=$(( credits + 1 ))
    else
        printf "Failed to add the Lab' task.\n" >&2
        failed=1
    fi
    if (( credits > 0 )); then
        printf 'Timer credited: +%ss.\n' \
            "$(( credits * timerAddSeconds ))" >&2
    fi
    (( failed == 0 ))
}

main "$@"
