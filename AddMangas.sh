#!/bin/bash

client=Virginie

# Liste des mangas (titres nettoyés)
mangas=(
    "One Piece" "Innocent"
)

for manga in "${mangas[@]}"; do
    echo "------------------------------------------------"
    read -p "Combien de tomes avez-vous pour '$manga' ? " nbtomes
    marvin add project "$manga #$client @Vanity @Ville @InPerson"
    
    # Vérifier si l'entrée est bien un nombre
    if [[ $nbtomes =~ ^[0-9]+$ ]]; then
        for ((i=1; i<=nbtomes; i++)); do
            echo "Exécution : marvin add project \"$manga Tome $i #$manga @Vanity @Ville @InPerson\""
            marvin add "$manga ($client) Tome $i #$manga @Vanity @Ville @InPerson ~1"
        done
    else
        echo "Passage à la suite (entrée non valide)."
    fi
done

echo "Terminé !"