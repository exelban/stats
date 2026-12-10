#!/bin/bash
set -eu

DMG_PATH="$HOME/Downloads/Stats.dmg"
MOUNT_PATH="/tmp/Stats"
APPLICATION_PATH="/Applications/"
LAUNCH_UID=""
OLD_PID=""

STEP=""

while [[ "$#" -gt 0 ]]; do case "$1" in
  -s|--step) STEP="$2"; shift;;
  -d|--dmg) DMG_PATH="$2"; shift;;
  -a|--app) APPLICATION_PATH="$2"; shift;;
  -m|--mount) MOUNT_PATH="$2"; shift;;
  -u|--user) LAUNCH_UID="$2"; shift;;
  --pid) OLD_PID="$2"; shift;;
  *) echo "Unknown parameter passed: $1"; exit 1;;
esac; shift; done

APP_DST="${APPLICATION_PATH%/}/Stats.app"
APP_SRC="${MOUNT_PATH%/}/Stats.app"

# When the script runs as root (admin auth path) but a target UID was passed,
# run the command as the original user in their login session.
run_as_user() {
    if [[ -n "$LAUNCH_UID" && "$(id -u)" == "0" ]]; then
        /bin/launchctl asuser "$LAUNCH_UID" /usr/bin/sudo -u "#$LAUNCH_UID" "$@"
    else
        "$@"
    fi
}

install_app() {
    local parent staging old
    parent="$(/usr/bin/dirname "$APP_DST")"
    staging="$(/usr/bin/mktemp -d "$parent/.Stats-update.XXXXXX")"

    if command -v ditto >/dev/null 2>&1; then
        ditto "$APP_SRC" "$staging/Stats.app"
    else
        cp -Rf "$APP_SRC" "$staging/Stats.app"
    fi

    old=""
    if [[ -e "$APP_DST" ]]; then
        old="$(/usr/bin/mktemp -d "$parent/.Stats-old.XXXXXX")"
        mv "$APP_DST" "$old/Stats.app"
    fi
    mv "$staging/Stats.app" "$APP_DST"

    rm -rf "$staging"
    if [[ -n "$old" ]]; then
        rm -rf "$old"
    fi
}

if [[ "$STEP" == "3" ]]; then
    /usr/bin/hdiutil detach "$MOUNT_PATH"
    /bin/rm -rf "$MOUNT_PATH"
    /bin/rm -rf "$DMG_PATH"

    echo "Done"
    exit 0
fi

# Older versions start this script without passing their PID.
if [[ -z "$OLD_PID" && "$(/bin/ps -p "$PPID" -o comm=)" == "$APP_DST/Contents/MacOS/Stats" ]]; then
    OLD_PID="$PPID"
fi

install_app
while [[ -n "$OLD_PID" ]] && kill -0 "$OLD_PID" 2>/dev/null; do
    sleep 0.1
done

if [[ "$STEP" == "2" ]]; then
    run_as_user /usr/bin/open -g "$APP_DST" --args --dmg "$DMG_PATH"
else
    run_as_user /usr/bin/open -g "$APP_DST"

    if run_as_user /usr/bin/hdiutil detach "$MOUNT_PATH" -force; then
        if [[ -d "$MOUNT_PATH" ]]; then
            run_as_user /bin/rmdir "$MOUNT_PATH"
        fi
        if [[ "$DMG_PATH" == */Downloads/*.dmg && "$DMG_PATH" != */../* ]]; then
            run_as_user /bin/rm -f "$DMG_PATH"
        fi
    fi
fi

echo "New version started"
