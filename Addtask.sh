#!/bin/bash

source ~/bin/SharedFunctions
scoreTask=60

#Main tagging function
tag_current() {

  type=( "Inbox" "Ordinateur" "Onglets" "Scripting" "Programming" "Installations" "Fichiers" "Recherches" "Organisation" "Menage" "Achats" "Administration" "Soin" "Boulot" "Bricolage" "Hobbys" "Slam" "Game_design" "Graphisme" "Articles" "Pyrotechnie" "Jeux_Videos" "Chanson" "Mangas" "Biblio" "Social" "Vente")
  device=( "AnyComputer" "NoDevice" "Pride" "Vanity" "Greed" "Despair")
  place=( "Anywhere" "Maison" "Ville" "Boulot" "HS")
  share=( "Unshareable" "InPerson" "Shareable" "Depending")

  #avoids repeating a tag over multiple tasks in a list
  coins=""; cate=""; appareil=""; location=""; partage=""; temps=""; priorite=""; extra=""; obligation=""

  cate=$(zenity --list "${type[@]}" "Projet" --column "" --text "$taskname" --title="Category" $zenityTall)
  if [ "$cate" == "Projet" ]; then
    cate=$(zenity --list "${projects[@]}" --column "" --text "$taskname" --title="Category" $zenityTall)
  fi
  #Automates tags when certain categories are chosen
  if [ "$cate" == "Organisation" ]; then
    appareil="AnyComputer"; location="Anywhere"; partage="Shareable"
  fi
  if [ "$cate" == "Onglets" ]; then
    appareil="AnyComputer"; location="Anywhere"; partage="Unshareable"; temps="20"; priorite=" *p3"
  fi
  if [ "$cate" == "Scripting" ]; then
    appareil="Pride"; location="Maison"; partage="Shareable"
  fi
  if [[ "$cate" == "Recherches" ]]; then
    partage="Unshareable"
  fi
  if [[ "$cate" == "Articles" || "$cate" == "Slam" ]]; then
    appareil="AnyComputer"; location="Anywhere"; partage="Unshareable"
  fi
  if [[ "$cate" == "Boulot" || "$cate" == "Administration" ]]; then
    partage="Shareable"
  fi
  if [[ "$cate" == "Bricolage" || "$cate" == "Menage" ]]; then
    location="Maison"; appareil="NoDevice"; partage="InPerson"
  fi
  if [ "$cate" == "Graphisme" ]; then
    appareil="Pride"
  fi
  #Closes if no category is chosen ie, you click "cancel"
  if [[ -z "$cate" ]]; then
    exit
  fi


  if [[ -z "$appareil" ]]; then
  appareil=$(zenity --list "${device[@]}" --column "" --text "$taskname" --title="Appareil" $zenitySmall)
  fi
  #Automates tags for location depending on the device
  if [[ "$appareil" == "Pride" || "$appareil" == "Despair" ]]; then
    location="Maison"
  fi
  if [[ "$appareil" == "Vanity" || "$appareil" == "Greed" ]]; then
    location="Anywhere"
  fi
  if [[ -z "$appareil" ]]; then
    exit
  fi

  if [[ -z "$location" ]]; then
  location=$(zenity --list "${place[@]}" --column "" --text "$taskname" --title="Location" $zenitySmall)
  fi
  if [[ -z "$location" ]]; then
    exit
  fi

  if [[ -z "$partage" ]]; then
  partage=$(zenity --list "${share[@]}" --column "" --text "$taskname" --title="Partage" $zenitySmall)
  fi

  if [ "$partage" == "Depending" ]; then
    extra=$extra" @Delayed"
  fi
  if [[ -z "$partage" ]]; then
    exit
  fi

  if [[ -z "$obligation" ]]; then
      obligation=$(zenity --list --title="Est-ce que c'est quelque chose qui doit vraiment être fait ? Pas juste une ambition ou une idée qui m'a frappé." --text="$taskname" \
    --column="Returns" --column="" --hide-column=1 $zenitySmall \
    "Actual" "Oui" \
    "Fancy" "Non")
  fi

  if [[ -z "$obligation" ]]; then
    exit
  fi

  #asks for the time in minute, can accept format like 4h as well
  if [[ -z "$temps" ]]; then
    temps=$(zenity --title "Temps estimé" --entry --text "$taskname")
  fi
  if [[ -z "$temps" ]]; then
    exit
  fi

  if [[ -z "$priorite" ]]; then

  priorite=$(zenity --list --title="Urgence" --text="$taskname" \
    --column="Returns" --column="" --hide-column=1 $zenitySmall \
    " *p1" "ASAP" \
    " *p2" "Si possible" \
    " *p3" "Peut attendre" \
    " " "Pas le feu au lac")
  fi
  if [[ -z "$priorite" ]]; then
    exit
  fi

  #Adds as many additionnal tags as needed, until the user chooses "Rien" or the task is marked as already done.  
  while true; do
    selection=$(zenity --list "Rien" "Récompense particulière" "Ajouter à la liste du jour" "Ajouter pour demain" "Ajouter pour plus tard" "SuperImportant" "Excluded" "Delayed" "Done" "Avec une note" --column "" --text "$taskname" --title="En plus" $zenityTall)
    case "$selection" in
      "Rien")
        break
        ;;
      "Récompense particulière")
        reward=$(zenity --title "Récompense" --entry --text "$taskname")
        if [[ ! -z "$reward" ]]; then
          coins=" \$$reward"
        fi
        ;;
      "Ajouter à la liste du jour")
        extra=$extra" +today"
        ;;
      "Ajouter pour demain")
        extra=$extra" +tomorrow"
        ;;
      "Ajouter pour plus tard")
        detail=$(zenity --title "Dans combien de jours ?" --entry --text "$taskname")
        extra=$extra" +"$detail"d"
        ;;
      "Avec une note")
        detail=$(zenity --title "Note à ajouter" --entry --text "$taskname")
        extra=$extra" --"$detail
        ;;
      "SuperImportant")
        extra=$extra" @SuperImportant"
        ;;
      "Excluded")
        extra=$extra" @Excluded"
        ;;
      "Delayed")
        extra=$extra" @Delayed"
        ;;
      "Done")
        extra=$extra" @Done"
        break
        ;;
    esac
  done

  #Actual output of the function
    tagging="#$cate @Untouched @$appareil @$location @$partage @$obligation ~$temps$priorite$extra$coins"
}


# Functions to handle different modes
processList() {
    echo "Processing list"

    while IFS= read -r line; do
      [ -z "$line" ] && continue
        taskname="$line"
        tag_current
        marvin add "$line $tagging"
        addToTemp $scoreTask
    done < "$list_file"
}


processListSimilar() {
    echo "Processing list"

    #Doesn't affect the name of added tasks, only used to display an exemple while tagging
    taskname=$(head -n 1 $list_file)
    taskname="Exemple de tâche : $taskname"
    tag_current

    while IFS= read -r line; do
      [ -z "$line" ] && continue
        #Not necessary, just sparing the marvin servers
        sleep 2
        marvin add "$line $tagging"
        addToTemp $scoreTask
    done < "$list_file"

}

processSelection() {
    echo "Processing selection"
    taskname=$(xsel)
    tag_current
    marvin add "$taskname $tagging"
    addToTemp $scoreTask
}

processPrompt() {
    #Used to add tasks one at a time until you don't have anymore idea, not using any predefined list
    echo "Processing prompt"
    taskname=$(zenity --title "Nom de tâche" --entry --text "La tache apparaitra dans Marvin.")
    while [[ ! -z "$taskname" ]]; do
        tag_current
        marvin add "$taskname $tagging"
        echo $(($timeTemp + $scoreTask)) > $tempCount
        taskname=$(zenity --title "Nom de tâche" --entry --text "La tache apparaitra dans Marvin.")
    done
}

processUnique () {
    taskname=$(zenity --title "Nom de tâche" --entry --text "La tache apparaitra dans Marvin.")
    tag_current
    marvin add "$taskname $tagging"
    addToTemp $scoreTask
}

processProject () {
    taskname=$(zenity --title "Nom de tâche" --entry --text "Le projet apparaitra dans Marvin.")
    tag_current
    marvin add project "$taskname $tagging"
    addToTemp $scoreTask
}

extractJson () {
  most_recent_file=$(ls -t $archiveMarvinFolder/AmazingMarvinBackup_*.json.lzma | head -n 1)
  xz -dk "$most_recent_file"
  jsonMarvin=$(ls -t $archiveMarvinFolder/*.json | head -n 1)

  echo "$archiveMarvinFolder"
  echo "$most_recent_file"
  echo "$jsonMarvin"
  

  #Use readarray to put projets into an array
  readarray -t projects < <(jq '.[] | select(.type == "project" and (.done == false or .done == null) and .backburner == false and (.recurring == false or .recurring == null) ) | .title' $jsonMarvin)
  rm $archiveMarvinFolder/*.json
  echo "${projects[@]}"


}

# Main script

# Check connection and exits if not. Can't add task to Marvin offline. Marvin works offline, but not the cli.
#//TODO check if the local server could do, then check if it's on, THEN check connection
check_internet
# Have to create the array before using function
declare -a projects
extractJson

echo "${projects[@]}"

if $connected; then
  # Parse command-line options
  case "$1" in
    -l) processList ;;
    -L) processListSimilar ;;
    -s) processSelection ;;
    -p) processPrompt ;;
    -u) processUnique ;;
    -P) processProject ;;
  esac
fi
