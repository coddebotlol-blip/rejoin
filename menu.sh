#!/data/data/com.termux/files/usr/bin/bash
#
# menu.sh - pick the game that the watchdog watches
#
# Reads the games out of config.json, writes the choice into
# config/active.json, starts the game once and hands the work over to
# rejoin.sh.
#
#   ./menu.sh        pick the game with a number
#   ./menu.sh 2      pick the game with the number 2
#

set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
CONFIG_FILE="$SCRIPT_DIR/config.json"
STATE_DIR="$SCRIPT_DIR/config"
ACTIVE_FILE="$STATE_DIR/active.json"

# The helpers of rejoin.sh are reused. Sourcing it does not start the
# watchdog, that only happens when the file is called directly.
# shellcheck source=rejoin.sh
. "$SCRIPT_DIR/rejoin.sh"

main() {
    mkdir -p "$STATE_DIR" 2>/dev/null || true

    local games
    games="$(list_games "$CONFIG_FILE")"
    if [ -z "$games" ]; then
        echo "No games found in $CONFIG_FILE"
        echo "Add one like this:"
        echo '  "games": { "Blox Fruits": 2753915549 }'
        return 1
    fi

    echo "Pick the game for the watchdog:"
    local index=0 name id
    while IFS="$(printf '\t')" read -r name id; do
        index=$((index + 1))
        printf '  %2d) %-24s placeId %s\n' "$index" "$name" "$id"
    done <<EOF
$games
EOF

    local choice="${1:-}"
    if [ -z "$choice" ]; then
        printf 'Number: '
        read -r choice
    fi

    if ! printf '%s' "$choice" | grep -qE '^[0-9]+$'; then
        echo "That is not a number."
        return 1
    fi

    local selected_name="" selected_id=""
    index=0
    while IFS="$(printf '\t')" read -r name id; do
        index=$((index + 1))
        if [ "$index" = "$choice" ]; then
            selected_name="$name"
            selected_id="$id"
            break
        fi
    done <<EOF
$games
EOF

    if [ -z "$selected_name" ]; then
        echo "There is no game with the number $choice."
        return 1
    fi

    # Remember the choice for the next boot.
    {
        printf '{\n'
        printf '  "name": "%s",\n' "$(json_escape "$selected_name")"
        printf '  "placeId": %s,\n' "$selected_id"
        printf '  "selected": "%s"\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf '}\n'
    } >"$ACTIVE_FILE"

    echo "Chosen: $selected_name (placeId $selected_id)"
    echo "Saved in $ACTIVE_FILE"

    # The first start is done here, the watchdog takes over afterwards.
    read_config || true
    read_active
    launch_game "the first start from the menu"

    echo "Starting the watchdog, stop it with ./rejoin.sh --stop"
    exec "$SCRIPT_DIR/rejoin.sh"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
