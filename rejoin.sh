#!/data/data/com.termux/files/usr/bin/bash
#
# rejoin.sh - Roblox auto rejoin watchdog
#
# Watches which app is in the foreground. As soon as Roblox is not in the
# foreground any more (crash, kick, connection loss, manual exit) the same
# game is started again through the Roblox deep link.
#
# Everything runs inside Termux. No root, no accessibility service, no special
# permissions apart from the one time "DUMP" grant that Android asks for when a
# normal app wants to read the activity stack.
#
#   ./rejoin.sh            run the watchdog until it is stopped
#   ./rejoin.sh --once     run a single check and exit (for termux-job-scheduler)
#   ./rejoin.sh --selftest show what the device reports (troubleshooting)
#   ./rejoin.sh --status   show the state of a running watchdog
#   ./rejoin.sh --stop     stop a running watchdog
#
# The way the foreground app is found lives in detect_foreground_package().
# Every Android version prints the activity stack a little differently, so the
# reading of the dump is kept in small functions that can be swapped. See
# "detect_method" in config.json.
#

set -u

# ---------------------------------------------------------------------------
# Where the files live
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
CONFIG_FILE="$SCRIPT_DIR/config.json"
STATE_DIR="$SCRIPT_DIR/config"
ACTIVE_FILE="$STATE_DIR/active.json"
LOG_FILE="$SCRIPT_DIR/rejoin.log"
PID_FILE="$STATE_DIR/watchdog.pid"
LAUNCH_STAMP="$STATE_DIR/.last_launch"

# ---------------------------------------------------------------------------
# Defaults. config.json overwrites them.
# ---------------------------------------------------------------------------
POLL_INTERVAL=25           # seconds between two checks
GRACE_SECONDS=3            # seconds to wait before a relaunch, for loading screens
NOTIFY_WATCH=0             # 1 = also watch the Roblox notifications
NOTIFY_INTERVAL=5          # seconds between two notification checks
DETECT_METHOD="auto"       # auto | activity | window | top
ROBLOX_PACKAGE="com.roblox.client"
RELAUNCH_MODE="always"     # always | process_gone
MIN_LAUNCH_GAP=20          # seconds that have to pass between two launches
DEEP_LINK_TEMPLATE="roblox://placeId=%s"

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
ACTIVE_NAME=""
ACTIVE_PLACE_ID=""

# ---------------------------------------------------------------------------
# Where the tools of Android live
#
# The PATH of Termux does not contain /system/bin, so "dumpsys" and "am" are
# not found by their plain name. They are looked up here once, otherwise the
# watchdog would silently see nothing.
# ---------------------------------------------------------------------------
DUMPSYS=""
AM=""
if [ -x "/system/bin/dumpsys" ]; then
    DUMPSYS="/system/bin/dumpsys"
elif command -v dumpsys >/dev/null 2>&1; then
    DUMPSYS="$(command -v dumpsys)"
fi
if [ -x "/system/bin/am" ]; then
    AM="/system/bin/am"
elif command -v am >/dev/null 2>&1; then
    AM="$(command -v am)"
fi

# ===========================================================================
# Small helpers
# ===========================================================================

# log <level> <message...>
# Writes a line with a timestamp into rejoin.log and to the terminal.
log() {
    local level="$1"
    shift
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') [$level] $*"
    printf '%s\n' "$line" >>"$LOG_FILE" 2>/dev/null || true
    printf '%s\n' "$line" >&2
}

# json_string <file> <key>
# Prints a string value of a flat json file without the quotes.
json_string() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 1
    tr '\n' ' ' <"$file" |
        sed -n "s/.*\"$key\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" |
        head -n1
}

# json_number <file> <key>
# Prints a number value of a flat json file.
json_number() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 1
    tr '\n' ' ' <"$file" |
        sed -n "s/.*\"$key\"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p" |
        head -n1
}

# json_true <file> <key>
# Succeeds when the key is set to true.
json_true() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 1
    tr '\n' ' ' <"$file" |
        grep -q "\"$key\"[[:space:]]*:[[:space:]]*true"
}

# json_escape <text>
# Escapes a text so it can be put into a json string.
json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# list_games <file>
# Prints "name<TAB>placeId" for every game of the config file.
list_games() {
    local file="$1" inner
    [ -f "$file" ] || return 1
    inner="$(tr '\n' ' ' <"$file" |
        sed -n 's/.*"games"[[:space:]]*:[[:space:]]*{\([^}]*\)}.*/\1/p')"
    [ -n "$inner" ] || return 1
    printf '%s\n' "$inner" | tr ',' '\n' | while IFS= read -r pair; do
        local name id
        name="$(printf '%s' "$pair" |
            sed -n 's/^[[:space:]]*"\([^"]*\)".*/\1/p')"
        id="$(printf '%s' "$pair" |
            sed -n 's/.*:[[:space:]]*\([0-9][0-9]*\).*/\1/p')"
        if [ -n "$name" ] && [ -n "$id" ]; then
            printf '%s\t%s\n' "$name" "$id"
        fi
    done
}

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

# read_config
# Loads config.json into the variables above.
read_config() {
    if [ ! -f "$CONFIG_FILE" ]; then
        log ERROR "config.json is missing in $SCRIPT_DIR"
        return 1
    fi

    local value
    value="$(json_number "$CONFIG_FILE" poll_interval)"
    [ -n "$value" ] && POLL_INTERVAL="$value"
    value="$(json_number "$CONFIG_FILE" grace_seconds)"
    [ -n "$value" ] && GRACE_SECONDS="$value"
    value="$(json_number "$CONFIG_FILE" notification_interval)"
    [ -n "$value" ] && NOTIFY_INTERVAL="$value"
    value="$(json_number "$CONFIG_FILE" min_launch_gap)"
    [ -n "$value" ] && MIN_LAUNCH_GAP="$value"
    value="$(json_string "$CONFIG_FILE" detect_method)"
    [ -n "$value" ] && DETECT_METHOD="$value"
    value="$(json_string "$CONFIG_FILE" roblox_package)"
    [ -n "$value" ] && ROBLOX_PACKAGE="$value"
    value="$(json_string "$CONFIG_FILE" relaunch_mode)"
    [ -n "$value" ] && RELAUNCH_MODE="$value"
    value="$(json_string "$CONFIG_FILE" deep_link)"
    [ -n "$value" ] && DEEP_LINK_TEMPLATE="$value"

    if json_true "$CONFIG_FILE" notification_watch; then
        NOTIFY_WATCH=1
    else
        NOTIFY_WATCH=0
    fi
}

# read_active
# Loads the game that was picked in menu.sh.
read_active() {
    ACTIVE_NAME="$(json_string "$ACTIVE_FILE" name)"
    ACTIVE_PLACE_ID="$(json_number "$ACTIVE_FILE" placeId)"
}

# ===========================================================================
# Finding the app that is in the foreground
#
# Every function below prints the package name of the foreground app.
# Three special answers are possible:
#   __UNKNOWN__  the dump was empty, nobody can tell
#   __DENIED__   Android did not allow the dump
#   a package    for example com.roblox.client
#
# The different functions are the seam that keeps this script alive when a
# new Android version prints the activity stack in a new way.
# ===========================================================================

# package_from_line <line>
# Takes a line of the dump and prints only the package name out of it.
package_from_line() {
    printf '%s\n' "$1" |
        grep -oE '[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+/[A-Za-z0-9_.$]+' |
        head -n1 | cut -d/ -f1
}

# fg_from_dumpsys_activity
# Reads "dumpsys activity activities".
#
# The name of the field that holds the resumed activity changed over time:
#   topResumedActivity=   Android 10 and newer
#   mResumedActivity:     many older builds
#   ResumedActivity:      for example Samsung One UI
#   mFocusedActivity=     fallback
#   mFocusedApp=          fallback
#   mCurrentFocus=        last fallback, it names the focused window
fg_from_dumpsys_activity() {
    local raw line pkg
    if [ -z "$DUMPSYS" ]; then
        printf '%s\n' "__UNKNOWN__"
        return 1
    fi
    raw="$("$DUMPSYS" activity activities 2>&1)"

    if [ -z "$raw" ]; then
        printf '%s\n' "__UNKNOWN__"
        return 1
    fi
    if printf '%s\n' "$raw" | grep -q 'Permission Denial'; then
        printf '%s\n' "__DENIED__"
        return 1
    fi

    for pattern in \
        '^[[:space:]]*topResumedActivity=' \
        '^[[:space:]]*mResumedActivity:' \
        '^[[:space:]]*ResumedActivity:' \
        '^[[:space:]]*mFocusedActivity=' \
        '^[[:space:]]*mFocusedApp=' \
        '^[[:space:]]*mCurrentFocus=' \
        '^[[:space:]]*mFocusedWindow=' \
        '^[[:space:]]*Resumed:'; do
        line="$(printf '%s\n' "$raw" | grep -m1 -E "$pattern" || true)"
        [ -z "$line" ] && continue
        pkg="$(package_from_line "$line")"
        if [ -n "$pkg" ]; then
            printf '%s\n' "$pkg"
            return 0
        fi
    done

    printf '%s\n' "__UNKNOWN__"
    return 1
}

# fg_from_dumpsys_window
# Reads "dumpsys window". Some builds keep the focus information there.
fg_from_dumpsys_window() {
    local raw line pkg
    if [ -z "$DUMPSYS" ]; then
        printf '%s\n' "__UNKNOWN__"
        return 1
    fi
    raw="$("$DUMPSYS" window 2>&1)"

    if [ -z "$raw" ]; then
        printf '%s\n' "__UNKNOWN__"
        return 1
    fi
    if printf '%s\n' "$raw" | grep -q 'Permission Denial'; then
        printf '%s\n' "__DENIED__"
        return 1
    fi

    for pattern in \
        '^[[:space:]]*mCurrentFocus=' \
        '^[[:space:]]*mFocusedApp=' \
        '^[[:space:]]*mFocusedWindow='; do
        line="$(printf '%s\n' "$raw" | grep -m1 -E "$pattern" || true)"
        [ -z "$line" ] && continue
        pkg="$(package_from_line "$line")"
        if [ -n "$pkg" ]; then
            printf '%s\n' "$pkg"
            return 0
        fi
    done

    printf '%s\n' "__UNKNOWN__"
    return 1
}

# fg_from_dumpsys_top
# Reads "dumpsys activity top". It prints the activity in its own format.
fg_from_dumpsys_top() {
    local raw line pkg
    if [ -z "$DUMPSYS" ]; then
        printf '%s\n' "__UNKNOWN__"
        return 1
    fi
    raw="$("$DUMPSYS" activity top 2>&1)"

    if [ -z "$raw" ]; then
        printf '%s\n' "__UNKNOWN__"
        return 1
    fi
    if printf '%s\n' "$raw" | grep -q 'Permission Denial'; then
        printf '%s\n' "__DENIED__"
        return 1
    fi

    line="$(printf '%s\n' "$raw" | grep -m1 -E '^[[:space:]]*ACTIVITY ' || true)"
    if [ -n "$line" ]; then
        pkg="$(printf '%s\n' "$line" | awk '{print $2}' | cut -d/ -f1)"
        if [ -n "$pkg" ]; then
            printf '%s\n' "$pkg"
            return 0
        fi
    fi

    printf '%s\n' "__UNKNOWN__"
    return 1
}

# detect_foreground_package
# The one place that decides how the foreground app is found.
#
# detect_method in config.json:
#   auto     try every method until one of them answers
#   activity only "dumpsys activity activities"
#   window   only "dumpsys window"
#   top      only "dumpsys activity top"
detect_foreground_package() {
    local answer
    case "$DETECT_METHOD" in
        activity) fg_from_dumpsys_activity; return $? ;;
        window)   fg_from_dumpsys_window;   return $? ;;
        top)      fg_from_dumpsys_top;      return $? ;;
    esac

    answer="$(fg_from_dumpsys_activity)"
    case "$answer" in
        __DENIED__|__UNKNOWN__)
            answer="$(fg_from_dumpsys_window)"
            ;;
    esac
    case "$answer" in
        __DENIED__|__UNKNOWN__)
            answer="$(fg_from_dumpsys_top)"
            ;;
    esac
    printf '%s\n' "$answer"
}

# roblox_process_alive
# True when the Roblox app is running, even if it is not in the foreground.
roblox_process_alive() {
    local pid
    pid="$(pidof "$ROBLOX_PACKAGE" 2>/dev/null | awk '{print $1}')"
    [ -n "$pid" ] && return 0

    # pidof cannot see the apps of other users on newer Android versions,
    # then the system itself has to answer.
    if "$DUMPSYS" activity processes 2>/dev/null | grep -q "$ROBLOX_PACKAGE"; then
        return 0
    fi
    return 1
}

# ===========================================================================
# Starting the game again
# ===========================================================================

# launch_game <reason>
# Opens the Roblox deep link of the chosen game.
launch_game() {
    local reason="${1:-unknown}"
    local uri now last

    if [ -z "$ACTIVE_PLACE_ID" ]; then
        log ERROR "There is no placeId, nothing to start"
        return 1
    fi

    # Never start two launches in a row, a game that crashes right away would
    # otherwise turn into a loop.
    now="$(date +%s)"
    last="$(cat "$LAUNCH_STAMP" 2>/dev/null || echo 0)"
    if [ "$((now - last))" -lt "$MIN_LAUNCH_GAP" ]; then
        log INFO "Skipped the start, the last one was $((now - last))s ago"
        return 1
    fi
    printf '%s' "$now" >"$LAUNCH_STAMP" 2>/dev/null || true

    uri="$(printf '%s' "$DEEP_LINK_TEMPLATE" | sed "s/%s/$ACTIVE_PLACE_ID/g")"
    log INFO "Starting $ACTIVE_NAME (placeId $ACTIVE_PLACE_ID) because of $reason"

    if command -v termux-open >/dev/null 2>&1; then
        termux-open "$uri" >/dev/null 2>&1
    else
        "$AM" start -a android.intent.action.VIEW -d "$uri" >/dev/null 2>&1
    fi
}

# ===========================================================================
# The check itself
# ===========================================================================

# check_once
# One round: is Roblox in the foreground, and if not, does it have to be
# started again?
check_once() {
    local state
    state="$(detect_foreground_package)"

    case "$state" in
        __DENIED__)
            log WARN "Android does not let Termux read the activity stack."
            log WARN "Grant it once from a computer:"
            log WARN "  adb shell pm grant com.termux android.permission.DUMP"
            log WARN "  adb shell pm grant com.termux android.permission.PACKAGE_USAGE_STATS"
            log WARN "The watchdog only watches until then, it never starts a game."
            return 0
            ;;
        __UNKNOWN__)
            log WARN "Could not read the foreground app, skipping this round."
            return 0
            ;;
    esac

    if [ "$state" = "$ROBLOX_PACKAGE" ]; then
        log INFO "Roblox is in the foreground"
        return 0
    fi

    log INFO "Roblox is not in the foreground ($state), waiting ${GRACE_SECONDS}s"

    # Optional quiet mode: only start the game again when Roblox is really
    # gone and not just in the background.
    if [ "$RELAUNCH_MODE" = "process_gone" ] && roblox_process_alive; then
        log INFO "Roblox is still running, the mode process_gone leaves it alone"
        return 0
    fi

    # Give Roblox a moment, a loading screen still belongs to Roblox.
    sleep "$GRACE_SECONDS"

    state="$(detect_foreground_package)"
    case "$state" in
        __DENIED__|__UNKNOWN__)
            log WARN "Lost the sight of the foreground app, nothing is started"
            return 0
            ;;
    esac

    if [ "$state" = "$ROBLOX_PACKAGE" ]; then
        log INFO "Roblox came back on its own, nothing to do"
        return 0
    fi

    launch_game "Roblox left the foreground ($state)"
}

# watchdog_loop [once]
# The endless part of the script.
watchdog_loop() {
    local once="${1:-0}"
    while true; do
        check_once
        [ "$once" = "1" ] && break
        sleep "$POLL_INTERVAL"
    done
}

# notification_loop
# Optional second eye. When Termux:API is installed and the notifications of
# Roblox are readable, a disconnect is noticed right away instead of waiting
# for the next poll.
notification_loop() {
    local text
    while true; do
        if command -v termux-notification-list >/dev/null 2>&1; then
            text="$(timeout 10 termux-notification-list 2>/dev/null || true)"
            if printf '%s' "$text" | grep -qiE 'roblox' &&
                printf '%s' "$text" |
                    grep -qiE 'disconnect|kicked|disconnected|connection lost|unable to connect|left the game'; then
                log INFO "A Roblox notification reports a disconnect, starting right away"
                launch_game "Roblox notification"
            fi
        fi
        sleep "$NOTIFY_INTERVAL"
    done
}

# ===========================================================================
# Commands
# ===========================================================================

# selftest
# Shows what the phone answers. This is the first thing to run when the
# watchdog does not react.
selftest() {
    read_config || true
    read_active

    echo "== Robo rejoin watchdog =="
    echo "  folder        : $SCRIPT_DIR"
    echo "  config        : $CONFIG_FILE"
    echo "  game          : ${ACTIVE_NAME:-<none>} (placeId ${ACTIVE_PLACE_ID:-<none>})"
    echo "  poll interval : ${POLL_INTERVAL}s"
    echo "  grace period  : ${GRACE_SECONDS}s"
    echo "  detect method : $DETECT_METHOD"
    echo "  roblox package: $ROBLOX_PACKAGE"
    echo "  relaunch mode : $RELAUNCH_MODE"
    echo

    echo "== programs =="
    local tool
    for tool in termux-open termux-wake-lock termux-notification-list pidof jq; do
        if command -v "$tool" >/dev/null 2>&1; then
            echo "  $tool: $(command -v "$tool")"
        else
            echo "  $tool: missing"
        fi
    done
    # The tools of Android are not in the PATH of Termux, they are called with
    # their full path.
    echo "  dumpsys: ${DUMPSYS:-missing (/system/bin/dumpsys not found)}"
    echo "  am:      ${AM:-missing (/system/bin/am not found)}"
    echo

    echo "== first lines of the activity dump =="
    "$DUMPSYS" activity activities 2>&1 | head -n 3 | sed 's/^/  /'
    echo

    echo "== foreground app =="
    local state
    state="$(detect_foreground_package)"
    echo "  detected: $state"
    case "$state" in
        __DENIED__)
            echo "  -> Termux may not read the activity stack yet."
            echo "  -> Run this once from a computer:"
            echo "       adb shell pm grant com.termux android.permission.DUMP"
            echo "       adb shell pm grant com.termux android.permission.PACKAGE_USAGE_STATS"
            ;;
        __UNKNOWN__)
            echo "  -> The dump did not contain a known field."
            if [ -z "$DUMPSYS" ]; then
                echo "  -> dumpsys was not found, the tools of Android live in"
                echo "     /system/bin and are not in the PATH of Termux."
            fi
            echo "  -> Look at the lines above and pick another detect_method,"
            echo "     or add the field of your phone to fg_from_dumpsys_activity()."
            ;;
        *)
            if [ "$state" = "$ROBLOX_PACKAGE" ]; then
                echo "  -> Roblox is in the foreground."
            else
                echo "  -> Another app is in the foreground: $state"
            fi
            ;;
    esac
    echo

    echo "== roblox process =="
    if roblox_process_alive; then
        echo "  $ROBLOX_PACKAGE is running"
    else
        echo "  $ROBLOX_PACKAGE is not running (or not visible)"
    fi
    echo

    echo "== wake lock =="
    if termux-wake-lock >/dev/null 2>&1; then
        echo "  termux-wake-lock works"
        termux-wake-unlock >/dev/null 2>&1
    else
        echo "  termux-wake-lock is missing, install termux-api"
    fi
    echo

    echo "== last log lines =="
    if [ -f "$LOG_FILE" ]; then
        tail -n 10 "$LOG_FILE" | sed 's/^/  /'
    else
        echo "  no log file yet"
    fi
}

# status
# Shows whether the watchdog runs and what it did last.
status() {
    local pid
    if [ -f "$PID_FILE" ]; then
        pid="$(cat "$PID_FILE" 2>/dev/null || echo "")"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            echo "The watchdog runs with pid $pid"
        else
            echo "The watchdog is not running (old pid file $pid)"
        fi
    else
        echo "The watchdog is not running"
    fi
    read_active
    echo "Game: ${ACTIVE_NAME:-<none>} (placeId ${ACTIVE_PLACE_ID:-<none>})"
    if [ -f "$LOG_FILE" ]; then
        echo
        echo "Last lines of the log:"
        tail -n 10 "$LOG_FILE"
    fi
}

# stop_watchdog
# Stops a running watchdog.
stop_watchdog() {
    local pid
    if [ ! -f "$PID_FILE" ]; then
        echo "The watchdog is not running"
        return 0
    fi
    pid="$(cat "$PID_FILE" 2>/dev/null || echo "")"
    if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
        rm -f "$PID_FILE"
        echo "The watchdog was not running any more"
        return 0
    fi
    kill "$pid" 2>/dev/null
    rm -f "$PID_FILE"
    echo "The watchdog with pid $pid was stopped"
}

# ===========================================================================
# Main
# ===========================================================================
main() {
    mkdir -p "$STATE_DIR" 2>/dev/null || true

    case "${1:-}" in
        --selftest) selftest; return 0 ;;
        --status)   status;   return 0 ;;
        --stop)     stop_watchdog; return 0 ;;
        --help|-h)
            sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            return 0
            ;;
    esac

    read_config || return 1
    read_active

    if [ -z "$ACTIVE_PLACE_ID" ]; then
        log ERROR "No game was chosen yet, run ./menu.sh first"
        return 1
    fi

    # Only one watchdog may run, the second one would start the game twice.
    if [ -f "$PID_FILE" ]; then
        local old
        old="$(cat "$PID_FILE" 2>/dev/null || echo "")"
        if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
            log INFO "The watchdog already runs with pid $old"
            return 0
        fi
    fi

    local single_shot=0
    [ "${1:-}" = "--once" ] && single_shot=1

    if [ "$single_shot" = "0" ]; then
        printf '%s' "$$" >"$PID_FILE" 2>/dev/null || true
        trap 'rm -f "$PID_FILE"; termux-wake-unlock >/dev/null 2>&1; kill 0; exit 0' INT TERM
        # The wake lock keeps the CPU awake, so Doze does not stop the watchdog.
        if termux-wake-lock >/dev/null 2>&1; then
            log INFO "The wake lock is held"
        else
            log WARN "termux-wake-lock failed, the phone may put the watchdog to sleep"
        fi
    fi

    log INFO "Watchdog started for $ACTIVE_NAME (placeId $ACTIVE_PLACE_ID), every ${POLL_INTERVAL}s"

    if [ "$NOTIFY_WATCH" = "1" ] && [ "$single_shot" = "0" ]; then
        if command -v termux-notification-list >/dev/null 2>&1; then
            notification_loop &
            log INFO "The Roblox notifications are watched as well"
        else
            log WARN "termux-notification-list is missing, install termux-api"
        fi
    fi

    watchdog_loop "$single_shot"
}

# Only run the watchdog when this file is called, not when it is sourced by
# menu.sh.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
