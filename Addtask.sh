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
# Local API server of the Marvin desktop app (app's API settings).
: "${marvinServerUrl:=http://127.0.0.1:12082}"
# Launcher for the desktop app, run when the server does not answer.
: "${marvinAppCommand:=amazingmarvin}"
# Seconds to wait for the app to come up after launching it.
: "${marvinStartupTimeout:=30}"
# Set to 0 to only report a closed app instead of starting it.
: "${marvinAutoStart:=1}"

# Pause between additions when reusing one set of tags for a whole list.
readonly sleepBetweenTasks=2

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
    return 1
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

    local title tagging added=0 failed=0 rc=0 noun=task statusFile
    [[ $target == project ]] && noun=project

    statusFile=$(mktemp) || die "Could not create a temporary file"

    while IFS=$'\t' read -r title tagging; do
        [[ -z $title ]] && continue
        if [[ $mode == similar ]]; then
            sleep "$sleepBetweenTasks"
        fi
        if add_one "$target" "$title" "$tagging"; then
            added=$(( added + 1 ))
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

    ensure_marvin_running || exit 1
    require_marvin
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
