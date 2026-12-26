#!/bin/sh
# Shows the newest crash log, or the one given, with the lines of the source that it went through.
#   scripts/crash.sh [log]
set -eu
if [ $# -gt 0 ]; then
    log=$1
else
    folder="$HOME/Library/Logs/Pluto"
    log=$(find "$folder" -name 'crash *.log' 2>/dev/null | sort | tail -1)
    if [ -z "$log" ]; then echo "There are no crash logs in $folder"; exit 0; fi
    echo "$log"
    echo
fi
uuid=$(sed -n 's/^Build: //p' "$log" | head -1)
symbols=$(dirname "$0")/../build/symbols/$uuid.dSYM/Contents/Resources/DWARF/Pluto
if [ ! -f "$symbols" ]; then
    cat "$log"
    echo
    echo "The symbols of this build ($uuid) are gone, so Pluto's own lines have no names."
    exit 0
fi
first=1
while IFS= read -r line; do
    case $line in
    "  Pluto 0x"*)
        at=${line#  Pluto }
        # All but the innermost are where a call returns to, which can already be the next line.
        if [ $first = 0 ]; then at=$(printf '0x%x' $((at - 4))); fi
        first=0
        atos -i -o "$symbols" "$at" | sed '/^$/d; s/ (in Pluto)//; s/^/  Pluto /'
        ;;
    "Where it was"* | "The same with"*) first=1; printf '%s\n' "$line" ;;
    "  "*) first=0; printf '%s\n' "$line" ;;
    *) printf '%s\n' "$line" ;;
    esac
done < "$log"
