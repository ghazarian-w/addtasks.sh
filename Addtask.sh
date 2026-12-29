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
# Probed by check_internet.
: "${connectivityUrl:=https://duckduckgo.com/}"
# Counter file the timer reads to award earned time. Points are added here, the
# timer itself lives elsewhere.
: "${tempCount:=$HOME/.local/state/addtasks/tempcount}"

# Points credited per task actually created.
readonly scoreTask=60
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

# Returns 0 when online, non-zero when not. Checks the endpoint the Marvin CLI
# needs over HTTP first (ICMP is often blocked, ping is not always installed).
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

# Credits points to the timer's counter, read from disk every time.
addToTemp() {
    local points=0
    [[ -r $tempCount ]] && points=$(<"$tempCount")
    [[ $points =~ ^-?[0-9]+$ ]] || points=0
    mkdir -p -- "$(dirname -- "$tempCount")" 2>/dev/null || true
    printf '%s\n' "$(( points + ${1:-0} ))" >"$tempCount"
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

# Adds a task and credits the timer only when marvin actually accepted it.
add_task() {
    if marvin add "$1"; then
        addToTemp "$scoreTask"
        return 0
    fi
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
    local extra='' coins='' selection='' reward='' detail=''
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

    # Tags cannot contain spaces: project titles ("Album photo") would
    # otherwise produce "#Album" followed by a stray word.
    tagging="#${cate// /_} @Untouched @$appareil @$location @$partage @$obligation ~$temps$priorite$extra$coins"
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
    if marvin add project "$taskname $tagging"; then
        addToTemp "$scoreTask"
    else
        printf 'Failed to add project: %s\n' "$taskname" >&2
        return 1
    fi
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
    check_internet || exit 1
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
