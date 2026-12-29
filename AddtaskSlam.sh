#!/usr/bin/env bash
#
# Adds the two recurring Slam sessions: the zone Slam on the 3rd Wednesday of the
# month and the Lab' on the 2nd Sunday. Dates that already passed this month roll
# over to next month instead of being added in the past.

set -uo pipefail

# Local API server of the Marvin desktop app. It listens on
# http://localhost:12082 unless the port/host was changed in the app's API
# settings; the CLI sends everything to it.
: "${marvinServerUrl:=http://127.0.0.1:12082}"
# Launcher for the desktop app, run when the server does not answer.
: "${marvinAppCommand:=amazingmarvin}"
# Seconds to wait for the app to come up after launching it.
: "${marvinStartupTimeout:=30}"
# Set to 0 to only report a closed app instead of starting it.
: "${marvinAutoStart:=1}"

# True when something listens on the app's local API port. Cheaper and more
# accurate than checking the internet: the CLI talks to this server, not to the
# cloud.
marvin_server_up() {
    local rest=${marvinServerUrl#*://}
    local host=${rest%%[:/]*}
    local port=${rest##*:}
    port=${port%%/*}

    (exec 3<>"/dev/tcp/$host/$port") 2>/dev/null
}

# Makes sure the desktop app is running, starting it if needed. Marvin is
# normally open all day, so the usual path is a single port check.
ensure_marvin_running() {
    marvin_server_up && return 0

    if [[ $marvinAutoStart != 1 ]]; then
        printf 'Amazing Marvin is not running (%s).\n' "$marvinServerUrl" >&2
        return 1
    fi
    if ! command -v "$marvinAppCommand" >/dev/null 2>&1; then
        printf '%s: command not found (is the Marvin desktop app installed?).\n' \
            "$marvinAppCommand" >&2
        return 1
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

    printf 'Marvin did not answer on %s after %ss.\n' \
        "$marvinServerUrl" "$marvinStartupTimeout" >&2
    command -v zenity >/dev/null 2>&1 &&
        zenity --warning \
            --text="Amazing Marvin did not start. Open the app and try again." \
            >/dev/null 2>&1
    return 1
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

main() {
    local zone lab

    zone=$(nth_weekday 3 Wednesday) || { printf 'Could not compute the zone Slam date.\n' >&2; return 1; }
    lab=$(nth_weekday 2 Sunday) || { printf "Could not compute the Lab' date.\n" >&2; return 1; }

    ensure_marvin_running || exit 1

    local failed=0
    marvin add "Aller à la zone Slam #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$zone" ||
        { printf 'Failed to add the zone Slam task.\n' >&2; failed=1; }
    marvin add "Aller au Lab' #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$lab" ||
        { printf "Failed to add the Lab' task.\n" >&2; failed=1; }
    (( failed == 0 ))
}

main "$@"
