#!/usr/bin/env bash
#
# addtask — interactive task/project creation for Amazing Marvin, tagged to a
# fixed vocabulary. See README.md for the modes and the tag meaning.

set -uo pipefail

### Configuration #############################################################
# Each of these can be overridden from the environment.

# One task per line for the list modes.
: "${list_file:=$HOME/Sync/Notes/Organisation/todo_list.md}"
# Where the Marvin CLI drops its backups; only read, newest one wins.
: "${archiveMarvinFolder:=$HOME/Documents/AmazingMarvinBackups}"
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
# Pause between additions when reusing one set of tags for a whole list.
readonly sleepBetweenTasks=2

### Zenity geometry ###########################################################
zenitySmall=(--height 500 --width 400)
zenityTall=(--height 2000)

### Tag vocabulary ############################################################
categories=( "Inbox" "Ordinateur" "Onglets" "Scripting" "Programming" "Installations" "Fichiers" "Recherches" "Organisation" "Menage" "Achats" "Administration" "Soin" "Boulot" "Bricolage" "Hobbys" "Slam" "Game_design" "Graphisme" "Articles" "Pyrotechnie" "Jeux_Videos" "Chanson" "Mangas" "Biblio" "Social" "Vente")
devices=( "AnyComputer" "NoDevice" "Pride" "Vanity" "Greed" "Despair")
places=( "Anywhere" "Maison" "Ville" "Boulot" "HS")
shares=( "Unshareable" "InPerson" "Shareable" "Depending")

# Tags implied by a category, as "device|location|share|minutes|priority".
# Empty fields are left for the prompts to fill in.
declare -A categoryRules=(
    [Organisation]="AnyComputer|Anywhere|Shareable||"
    [Onglets]="AnyComputer|Anywhere|Unshareable|20| *p3"
    [Scripting]="Pride|Maison|Shareable||"
    [Recherches]="||Unshareable||"
    [Articles]="AnyComputer|Anywhere|Unshareable||"
    [Slam]="AnyComputer|Anywhere|Unshareable||"
    [Boulot]="||Shareable||"
    [Administration]="||Shareable||"
    [Bricolage]="NoDevice|Maison|InPerson||"
    [Menage]="NoDevice|Maison|InPerson||"
    [Graphisme]="Pride|||"
)

### Helpers ###################################################################

usage() {
    cat <<EOF
Usage: $(basename -- "$0") MODE

  -l, --list            add every line of: ${list_file}
  -L, --list-similar    same, but tag once and reuse the tags for the whole list
  -s, --selection       add the current X/Wayland text selection
  -p, --prompt          add tasks one at a time until the prompt is cancelled
  -u, --unique          add a single task
  -P, --project         add a single project
  -h, --help            show this help

Cancelling any dialog ends the run, including a list that is half processed;
this is deliberate and is the way to stop a batch.
EOF
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

# Ends the run when a zenity answer is empty (Cancel / window closed).
# Intentional: cancelling is how a batch is stopped.
abort_if_cancelled() {
    [[ -n ${1:-} ]] || exit 0
}

require_marvin() {
    command -v marvin >/dev/null 2>&1 ||
        die "marvin: command not found (is the Marvin CLI installed and on PATH?)"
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
    command -v zenity >/dev/null 2>&1 &&
        zenity --warning \
            --text="Amazing Marvin did not start. Open the app and try again." \
            >/dev/null 2>&1
    return 1
}

# Feeds a substitution into $categoryRules. Fields left empty keep whatever the
# prompts already collected.
apply_category_rules() {
    local rule=${categoryRules[$1]-}
    [[ -n $rule ]] || return 0

    local device place share minutes priority
    IFS='|' read -r device place share minutes priority <<<"$rule"
    appareil=${device:-$appareil}
    location=${place:-$location}
    partage=${share:-$partage}
    temps=${minutes:-$temps}
    priorite=${priority:-$priorite}
}

# The project list is only needed when "Projet" is picked, so the (slow)
# decompression of the latest backup happens there and not at startup.
declare -a projects=()
projectsLoaded=0

load_projects() {
    (( projectsLoaded )) && return 0
    extractJson || return 1
    projectsLoaded=1
}

# Returns the newest Marvin backup, or fails when the folder holds none.
most_recent_backup() {
    local file
    local newest=''
    shopt -s nullglob
    for file in "$archiveMarvinFolder"/AmazingMarvinBackup_*.json.lzma; do
        [[ -z $newest || $file -nt $newest ]] && newest=$file
    done
    shopt -u nullglob

    [[ -n $newest ]] || return 1
    printf '%s\n' "$newest"
}

# Fills $projects from the newest backup.
#
# Streams the archive straight into jq: the old version decompressed into the
# backup folder, failed on the second run ("File exists") and then silently
# reused the stale .json, and filtered the folder with an unquoted `rm *.json`.
extractJson() {
    local backup
    backup=$(most_recent_backup) ||
        die "No AmazingMarvinBackup_*.json.lzma in $archiveMarvinFolder"
    command -v jq >/dev/null 2>&1 || die "jq is required to read the project list"
    command -v xz >/dev/null 2>&1 || die "xz is required to read the project list"

    readarray -t projects < <(
        xz -dc -- "$backup" |
            jq -r '.[]
                   | select(.type == "project"
                            and (.done == false or .done == null)
                            and .backburner == false
                            and (.recurring == false or .recurring == null))
                   | .title'
    )

    printf 'Loaded %d project(s) from %s\n' \
        "${#projects[@]}" "$(basename -- "$backup")" >&2
}

# Reports what marvin refused instead of failing silently.
add_task() {
    marvin add "$1" && return 0
    printf 'Failed to add: %s\n' "$1" >&2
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

### Main tagging function #####################################################

# Asks for the tags of $taskname and stores the result in $tagging.
tag_current() {
    local cate='' appareil='' location='' partage='' obligation='' temps='' priorite=''
    local extra='' coins='' selection='' reward='' detail='' cate_tag=''
    tagging=
    taskname=${taskname:-}

    cate=$(zenity --list --title "Category" --text "$taskname" --column "" \
        "${categories[@]}" "Projet" "${zenityTall[@]}")
    abort_if_cancelled "$cate"

    if [[ $cate == "Projet" ]]; then
        load_projects || die "Could not load the project list."
        cate=$(zenity --list --title "Category" --text "$taskname" --column "" \
            "${projects[@]}" "${zenityTall[@]}")
        abort_if_cancelled "$cate"
    fi

    apply_category_rules "$cate"

    if [[ -z $appareil ]]; then
        appareil=$(zenity --list --title "Appareil" --text "$taskname" --column "" \
            "${devices[@]}" "${zenitySmall[@]}")
        abort_if_cancelled "$appareil"
    fi
    # The device usually implies the location.
    case $appareil in
        Pride | Despair) location="Maison" ;;
        Vanity | Greed) location="Anywhere" ;;
    esac

    if [[ -z $location ]]; then
        location=$(zenity --list --title "Location" --text "$taskname" --column "" \
            "${places[@]}" "${zenitySmall[@]}")
        abort_if_cancelled "$location"
    fi

    if [[ -z $partage ]]; then
        partage=$(zenity --list --title "Partage" --text "$taskname" --column "" \
            "${shares[@]}" "${zenitySmall[@]}")
        abort_if_cancelled "$partage"
    fi
    [[ $partage == "Depending" ]] && extra+=" @Delayed"

    if [[ -z $obligation ]]; then
        obligation=$(zenity --list \
            --title="Est-ce que c'est quelque chose qui doit vraiment être fait ? Pas juste une ambition ou une idée qui m'a frappé." \
            --text "$taskname" --column "Returns" --column "" --hide-column=1 \
            "Actual" "Oui" "Fancy" "Non" "${zenitySmall[@]}")
        abort_if_cancelled "$obligation"
    fi

    if [[ -z $temps ]]; then
        temps=$(zenity --title "Temps estimé" --entry --text "$taskname")
        abort_if_cancelled "$temps"
    fi

    if [[ -z $priorite ]]; then
        priorite=$(zenity --list --title "Urgence" --text "$taskname" \
            --column "Returns" --column "" --hide-column=1 \
            " *p1" "ASAP" " *p2" "Si possible" " *p3" "Peut attendre" \
            " " "Pas le feu au lac" "${zenitySmall[@]}")
        abort_if_cancelled "$priorite"
    fi

    # Extra tags, until "Rien" (or a cancelled dialog) is picked.
    while true; do
        selection=$(zenity --list --title "En plus" --text "$taskname" --column "" \
            "Rien" "Récompense particulière" "Ajouter à la liste du jour" \
            "Ajouter pour demain" "Ajouter pour plus tard" "SuperImportant" \
            "Excluded" "Delayed" "Done" "Avec une note" "${zenityTall[@]}")
        case "$selection" in
            "" | "Rien")
                break
                ;;
            "Récompense particulière")
                reward=$(zenity --title "Récompense" --entry --text "$taskname")
                [[ -z $reward ]] || coins=" \$$reward"
                ;;
            "Ajouter à la liste du jour")
                extra+=" +today"
                ;;
            "Ajouter pour demain")
                extra+=" +tomorrow"
                ;;
            "Ajouter pour plus tard")
                detail=$(zenity --title "Dans combien de jours ?" --entry --text "$taskname")
                extra+=" +${detail}d"
                ;;
            "Avec une note")
                detail=$(zenity --title "Note à ajouter" --entry --text "$taskname")
                extra+=" --$detail"
                ;;
            "SuperImportant")
                extra+=" @SuperImportant"
                ;;
            "Excluded")
                extra+=" @Excluded"
                ;;
            "Delayed")
                extra+=" @Delayed"
                ;;
            "Done")
                extra+=" @Done"
                break
                ;;
        esac
    done

    # Marvin resolves #category server-side, and a quoted name keeps its spaces:
    # unquoted, "#Album photo" would be read as #Album plus a stray word, and an
    # underscored #Album_photo does not match the project "Album photo".
    if [[ $cate == *" "* ]]; then
        cate_tag="#\"$cate\""
    else
        cate_tag="#$cate"
    fi
    tagging="$cate_tag @Untouched @$appareil @$location @$partage @$obligation ~$temps$priorite$extra$coins"
}

### Modes #####################################################################

# Tags each line individually.
processList() {
    local line added=0 failed=0
    require_list
    while IFS= read -r line; do
        [[ -z $line ]] && continue
        taskname=$line
        tag_current
        if add_task "$line $tagging"; then
            added=$(( added + 1 ))
        else
            failed=$(( failed + 1 ))
        fi
    done <"$list_file"
    printf 'Added %d task(s), %d failure(s).\n' "$added" "$failed" >&2
    (( failed == 0 ))
}

# Tags once and reuses the tags for the whole list; the task names are untouched.
processListSimilar() {
    local line added=0 failed=0 example
    require_list
    example=$(head -n 1 "$list_file")
    [[ -n $example ]] || die "Task list is empty: $list_file"

    taskname="Exemple de tâche : $example"
    tag_current

    while IFS= read -r line; do
        [[ -z $line ]] && continue
        # Spares the marvin servers.
        sleep "$sleepBetweenTasks"
        if add_task "$line $tagging"; then
            added=$(( added + 1 ))
        else
            failed=$(( failed + 1 ))
        fi
    done <"$list_file"
    printf 'Added %d task(s), %d failure(s).\n' "$added" "$failed" >&2
    (( failed == 0 ))
}

processSelection() {
    taskname=$(read_selection)
    abort_if_cancelled "$taskname"
    tag_current
    add_task "$taskname $tagging"
}

# One task at a time until the name prompt is cancelled (the normal way out,
# hence the explicit success status: the cancelled zenity call returns 1).
processPrompt() {
    local failed=0
    taskname=$(zenity --title "Nom de tâche" --entry --text "La tache apparaitra dans Marvin.")
    while [[ -n $taskname ]]; do
        tag_current
        add_task "$taskname $tagging" || failed=1
        taskname=$(zenity --title "Nom de tâche" --entry --text "La tache apparaitra dans Marvin.")
    done
    (( failed == 0 ))
    return 0
}

processUnique() {
    taskname=$(zenity --title "Nom de tâche" --entry --text "La tache apparaitra dans Marvin.")
    abort_if_cancelled "$taskname"
    tag_current
    add_task "$taskname $tagging"
}

processProject() {
    taskname=$(zenity --title "Nom de tâche" --entry --text "Le projet apparaitra dans Marvin.")
    abort_if_cancelled "$taskname"
    tag_current
    marvin add project "$taskname $tagging" && return 0
    printf 'Failed to add project: %s\n' "$taskname" >&2
    return 1
}

### Entry point ###############################################################

main() {
    local mode=${1:-}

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

    # The Marvin CLI cannot work offline even though Marvin itself can.
    ensure_marvin_running || exit 1
    require_marvin

    case "$mode" in
        -l | --list) processList ;;
        -L | --list-similar) processListSimilar ;;
        -s | --selection) processSelection ;;
        -p | --prompt) processPrompt ;;
        -u | --unique) processUnique ;;
        -P | --project) processProject ;;
    esac
}

main "$@"
