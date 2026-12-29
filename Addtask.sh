#!/usr/bin/env bash
#
# addtask — add tasks and projects to Amazing Marvin.
#
# The tagging itself happens in TagDialog.py (one GTK window: task name,
# category/project picker, tag groups, extras). This script decides where the
# task names come from, hands them to the dialog and passes what comes back to
# `marvin add`. See README.md.

set -uo pipefail

scriptDir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
dialog="$scriptDir/TagDialog.py"

### Configuration #############################################################
# Each of these can be overridden from the environment.

# One task per line for the list modes.
: "${list_file:=$HOME/Sync/Notes/Organisation/todo_list.md}"

# Pause between additions when reusing one set of tags for a whole list.
readonly sleepBetweenTasks=2

# Every task actually added earns time on the `timer` balance: the entertainment
# allowance of timer.sh, which has to be recharged manually. Seconds per added
# task; 0 turns the credit off.
: "${timerAddSeconds:=60}"
# The command used for that credit: `timer add-seconds N`.
: "${timerAddCommand:=timer}"

### Helpers ###################################################################

usage() {
    cat <<EOF
Usage: $(basename -- "$0") MODE

  -l, --list            tag every line of: ${list_file}
  -L, --list-similar    tag once and reuse the tags for the whole list
  -s, --selection       tag the current X/Wayland text selection
  -p, --prompt          tag tasks one at a time until the window is closed
  -u, --unique          tag a single task
  -P, --project         create a single project
  -h, --help            show this help

Closing the tag window ends the run, including a list that is half processed;
this is deliberate and is the way to stop a batch. Tasks already confirmed are
kept.
EOF
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

require_marvin() {
    command -v marvin >/dev/null 2>&1 ||
        die "marvin: command not found (is the Marvin CLI installed and on PATH?)"
}

require_dialog() {
    [[ -f $dialog ]] || die "TagDialog.py not found next to this script: $dialog"
    command -v python3 >/dev/null 2>&1 || die "python3: command not found"
}

require_list() {
    [[ -r $list_file ]] || die "Task list not found: $list_file"
}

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

read_selection() {
    if command -v xsel >/dev/null 2>&1; then
        xsel -b
    elif command -v wl-paste >/dev/null 2>&1; then
        wl-paste --no-newline
    elif command -v xclip >/dev/null 2>&1; then
        xclip -selection clipboard -o
    else
        die "No clipboard tool found (install xsel, wl-clipboard or xclip)"
    fi
}

# Sends one accepted task to the CLI.
add_one() {
    local target=$1 title=$2 tagging=$3
    if [[ $target == project ]]; then
        marvin add project "$title $tagging"
    else
        marvin add "$title $tagging"
    fi
}

### Timer #####################################################################
# timer.sh tracks an entertainment allowance that has to be recharged by hand,
# and `timer add-seconds N` recharges it (it stops its daemon, edits the balance
# and restarts it if it was running). Adding a task is what earns the time, so
# every successful `marvin add` credits it. Never fatal: the timer is a bonus,
# and a missing or broken one must not fail the run.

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

### Dialog bridge #############################################################

# Runs the dialog and feeds every line it accepts to marvin.
#
#   run_dialog <single|prompt|list|similar> <task|project> [dialog options...]
#
# The dialog writes "<title>\t<tags>" per accepted task, flushed as soon as the
# task is confirmed, so a crash or a cancel never loses what came before.
run_dialog() {
    local mode=$1 target=$2
    shift 2

    local title tagging added=0 failed=0 credits=0 rc=0 noun=task statusFile
    [[ $target == project ]] && noun=project

    statusFile=$(mktemp) || die "Could not create a temporary file"

    while IFS=$'\t' read -r title tagging; do
        [[ -z $title ]] && continue
        if [[ $mode == similar ]]; then
            sleep "$sleepBetweenTasks"
        fi
        if add_one "$target" "$title" "$tagging"; then
            added=$(( added + 1 ))
            credit_timer && credits=$(( credits + 1 ))
        else
            printf 'Failed to add: %s\n' "$title" >&2
            failed=$(( failed + 1 ))
        fi
    done < <(python3 -- "$dialog" --mode "$mode" "$@"
             printf '%s\n' "$?" >"$statusFile")

    rc=$(<"$statusFile")
    rm -f -- "$statusFile"
    if (( added + failed > 0 )); then
        printf 'Added %d %s(s), %d failure(s).\n' "$added" "$noun" "$failed" >&2
    fi
    if (( credits > 0 )); then
        printf 'Timer credited: +%ss.\n' \
            "$(( credits * timerAddSeconds ))" >&2
    fi

    (( rc == 0 )) || return 1
    (( failed == 0 ))
}

### Entry point ###############################################################

main() {
    local mode=${1:-} name=

    case "$mode" in
        -h | --help)
            usage
            exit 0
            ;;
        -l | --list | -L | --list-similar | -s | --selection | \
            -p | --prompt | -u | --unique | -P | --project) ;;
        "")
            usage >&2
            exit 2
            ;;
        *)
            printf 'Unknown mode: %s\n\n' "$mode" >&2
            usage >&2
            exit 2
            ;;
    esac

    require_marvin
    ensure_marvin_running
    require_dialog

    case "$mode" in
        -l | --list)
            require_list
            run_dialog list task --list-file "$list_file"
            ;;
        -L | --list-similar)
            require_list
            run_dialog similar task --list-file "$list_file"
            ;;
        -s | --selection)
            name=$(read_selection)
            [[ -n $name ]] || exit 0
            run_dialog single task --name "$name"
            ;;
        -p | --prompt)
            run_dialog prompt task --heading "Nom de la tâche"
            ;;
        -u | --unique)
            run_dialog single task
            ;;
        -P | --project)
            run_dialog single project --heading "Nom du projet"
            ;;
    esac
}

main "$@"
