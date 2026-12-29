#!/usr/bin/env bash
#
# Creates one project per manga and one task per volume.

set -uo pipefail

scriptDir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=SharedFunctions
source "$scriptDir/SharedFunctions"

client=Virginie
# A second run re-adds the project entries; set to 0 to only add volumes.
createProjects=1
# Tags shared by every manga entry.
mangaTags="@Vanity @Ville @InPerson"

# Tags cannot contain spaces, so "One Piece" becomes "#One_Piece" instead of the
# broken "#One Piece".
tag_for() {
    printf '#%s\n' "${1// /_}"
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

main() {
    local mangas=( "One Piece" "Innocent" )
    local manga nbtomes tag task volume project

    command -v marvin >/dev/null 2>&1 ||
        die "marvin: command not found (is the Marvin CLI installed and on PATH?)"

    for manga in "${mangas[@]}"; do
        printf -- '------------------------------------------------\n'
        read -r -p "Combien de tomes avez-vous pour '$manga' ? " nbtomes

        tag=$(tag_for "$manga")
        project="$manga $(tag_for "$client") $mangaTags"

        if (( createProjects )); then
            printf 'Ajout du projet : %s\n' "$project"
            marvin add project "$project" ||
                printf 'Échec du projet : %s\n' "$manga" >&2
        fi

        if [[ ! $nbtomes =~ ^[0-9]+$ ]]; then
            printf 'Entrée non valide, passage à la suite.\n'
            continue
        fi

        for (( volume = 1; volume <= nbtomes; volume++ )); do
            task="$manga ($client) Tome $volume $tag $mangaTags ~1"
            printf 'Ajout : %s\n' "$task"
            marvin add "$task" ||
                printf 'Échec : %s Tome %s\n' "$manga" "$volume" >&2
        done
    done

    printf 'Terminé !\n'
}

main "$@"
