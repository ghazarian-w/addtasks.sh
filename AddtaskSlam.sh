#!/usr/bin/env bash
#
# Adds the two recurring Slam sessions: the zone Slam on the 3rd Wednesday of the
# month and the Lab' on the 2nd Sunday. Dates that already passed this month roll
# over to next month instead of being added in the past.

set -uo pipefail

# Probed by check_internet; overridable from the environment.
: "${connectivityUrl:=https://duckduckgo.com/}"

# Returns 0 when online, non-zero when not.
check_internet() {
    local host=${connectivityUrl#*://}
    host=${host%%/*}

    printf 'Checking internet connectivity...\n' >&2

    if command -v curl >/dev/null 2>&1 &&
        curl -fsS --max-time 5 -o /dev/null "$connectivityUrl" 2>/dev/null; then
        printf 'Connected to the internet.\n' >&2
        return 0
    fi
    if command -v ping >/dev/null 2>&1 && ping -q -c 1 -W 2 "$host" >/dev/null 2>&1; then
        printf 'Connected to the internet.\n' >&2
        return 0
    fi

    printf 'No internet connection. Please check your network settings.\n' >&2
    command -v zenity >/dev/null 2>&1 &&
        zenity --warning \
            --text="No internet connection. Please check your network settings." \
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

    check_internet || exit 1

    local failed=0
    marvin add "Aller à la zone Slam #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$zone" ||
        { printf 'Failed to add the zone Slam task.\n' >&2; failed=1; }
    marvin add "Aller au Lab' #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$lab" ||
        { printf "Failed to add the Lab' task.\n" >&2; failed=1; }
    (( failed == 0 ))
}

main "$@"
