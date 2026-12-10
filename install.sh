#!/data/data/com.termux/files/usr/bin/bash
#
# install.sh - prepare Termux for the Roblox rejoin watchdog
#
# Run this once inside Termux:
#
#   cd /path/to/roblox-rejoin-watchdog
#   ./install.sh
#
# It installs the missing packages, makes the scripts runnable and hooks the
# watchdog into Termux:Boot so it comes back after a restart.
#

set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
BOOT_SOURCE="$SCRIPT_DIR/.termux/boot/start-watchdog"
BOOT_DIR="$HOME/.termux/boot"
BOOT_TARGET="$BOOT_DIR/start-watchdog"

say() {
    printf '%s\n' "$*"
}

step() {
    say ""
    say "==> $*"
}

# ---------------------------------------------------------------------------
# 1. Are we running inside Termux?
# ---------------------------------------------------------------------------
step "Checking the environment"

if [ -z "${PREFIX:-}" ] || [ ! -d "${PREFIX:-/nonexistent}" ]; then
    say "This script has to run inside Termux, not in a normal Linux shell."
    exit 1
fi
say "  Termux found in $PREFIX"

# ---------------------------------------------------------------------------
# 2. Packages
# ---------------------------------------------------------------------------
step "Installing the packages"
say "  termux-api      -> termux-open, termux-wake-lock, termux-notification-list"
say "  termux-services -> optional, runs background services"

if command -v pkg >/dev/null 2>&1; then
    pkg install -y termux-api termux-services || say "  a package could not be installed, continue anyway"
else
    say "  pkg is not available, please run: pkg install termux-api termux-services"
fi

# ---------------------------------------------------------------------------
# 3. Folders and permissions
# ---------------------------------------------------------------------------
step "Preparing the folders"
mkdir -p "$SCRIPT_DIR/config"
say "  $SCRIPT_DIR/config"

step "Making the scripts runnable"
chmod +x "$SCRIPT_DIR"/*.sh "$BOOT_SOURCE" 2>/dev/null || true
say "  done"

# ---------------------------------------------------------------------------
# 4. Termux:Boot
# ---------------------------------------------------------------------------
step "Looking for Termux:Boot"

boot_installed=0
# A normal app may only see its own packages, so several ways are tried.
if pm path com.termux.boot 2>/dev/null | grep -q 'package:'; then
    boot_installed=1
elif dumpsys package com.termux.boot 2>/dev/null | grep -q 'com.termux.boot'; then
    boot_installed=1
fi

if [ "$boot_installed" = "1" ]; then
    mkdir -p "$BOOT_DIR"
    ln -sf "$BOOT_SOURCE" "$BOOT_TARGET"
    say "  Termux:Boot is installed."
    say "  $BOOT_TARGET now points at $BOOT_SOURCE"
    say "  The watchdog starts automatically after the next restart."
else
    say "  Termux:Boot is not installed."
    say "  Install it from F-Droid: https://f-droid.org/packages/com.termux.boot/"
    say "  Then run this script again, or copy the file by hand:"
    say "    mkdir -p $BOOT_DIR"
    say "    cp $BOOT_SOURCE $BOOT_TARGET"
fi

# ---------------------------------------------------------------------------
# 5. The permission that makes the foreground app visible
# ---------------------------------------------------------------------------
step "Checking the permission to read the foreground app"

dump_granted=0
if dumpsys package com.termux 2>/dev/null |
    grep -q 'android.permission.DUMP: granted=true'; then
    dump_granted=1
fi

if [ "$dump_granted" = "1" ]; then
    say "  Termux may read the activity stack, the watchdog sees the foreground app."
else
    say "  Termux may not read the activity stack yet."
    say "  Android only allows that with the DUMP permission. It is granted once"
    say "  from a computer, no root needed:"
    say ""
    say "    adb shell pm grant com.termux android.permission.DUMP"
    say "    adb shell pm grant com.termux android.permission.PACKAGE_USAGE_STATS"
    say ""
    say "  Without it the watchdog runs but never starts a game."
fi

# ---------------------------------------------------------------------------
# 6. Next steps
# ---------------------------------------------------------------------------
step "Ready"
say "  1. pick a game     cd $SCRIPT_DIR && ./menu.sh"
say "  2. test the check  cd $SCRIPT_DIR && ./rejoin.sh --selftest"
say "  3. start it now    cd $SCRIPT_DIR && ./rejoin.sh"
say "  4. stop it         cd $SCRIPT_DIR && ./rejoin.sh --stop"
say ""
say "  The games are in $SCRIPT_DIR/config.json"
say "  The log is written into $SCRIPT_DIR/rejoin.log"
