#!/bin/bash

# Function to get the date of a specific day of the week
get_date_of_day() {
    local day_number=$1
    local day_name=$2

    # Get the current month and year
    local current_month=$(date +%m)
    local current_year=$(date +%Y)

    # Get the first day of the month
    local first_day=$(date -d "${current_year}-${current_month}-01" +%u)

    # Calculate the day of the week of the desired day
    local target_day=$(( ((day_number - 1) * 7 + (7 + $(date -d "Sun,Mon,Tue,Wed,Thu,Fri,Sat" --date="$day_name" +%u) - first_day) % 7) + 1))

    # Get the date of the desired day
    local target_date=$(date -d "${current_year}-${current_month}-01 +$((target_day - 1)) days" +%Y-%m-%d)

    echo $target_date
}

zone=$(get_date_of_day 3 Wednesday)
lab=$(get_date_of_day 2 Sunday)

check_internet

if $connected; then
    marvin add "Aller à la zone Slam #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$zone"
    marvin add "Aller au Lab' #Slam @NoDevice @Ville @Unshareable ~180 *p1 +$lab"
fi

