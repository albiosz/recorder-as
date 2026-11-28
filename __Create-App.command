#!/usr/bin/env bash
# __Create-App.command – creates a small starter app, "RecorderAS", so that you can
# start a recording with Spotlight (Cmd+Space) or a keyboard shortcut.
#
# Why it is needed: Spotlight/Siri may not open .command files in Terminal directly
# ("Siri is not allowed to open documents in Terminal"). An app may do that,
# after you have allowed it once to control Terminal.
#
# The app points to __Record.command in THIS folder. If you move the folder,
# just start this file again.

HERE="$(cd "$(dirname "$0")" && pwd)"
TARGET="$HERE/__Record.command"
APP_DIR="${APPS_DIR:-$HOME/Applications}"

if [[ ! -f "$TARGET" ]]; then
  echo "__Record.command not found in $HERE" >&2
  read -r -p "Press Enter to quit ..."
  exit 1
fi

mkdir -p "$APP_DIR"

# Prepare the path for AppleScript text (escape backslashes and quotes)
ESC="${TARGET//\\/\\\\}"; ESC="${ESC//\"/\\\"}"

# If Terminal is not running yet, it opens an empty window of its own on launch.
# Then we use that one instead of opening a second one.
for NAME in RecorderAS; do
  APP="$APP_DIR/$NAME.app"
  rm -rf "$APP"
  osacompile -o "$APP" \
    -e 'on run' \
    -e "set cmd to \"exec \" & quoted form of \"$ESC\"" \
    -e 'set wasRunning to application "Terminal" is running' \
    -e 'tell application "Terminal"' \
    -e 'if wasRunning then' \
    -e 'do script cmd' \
    -e 'else' \
    -e 'activate' \
    -e 'repeat 30 times' \
    -e 'if (count of windows) > 0 then exit repeat' \
    -e 'delay 0.1' \
    -e 'end repeat' \
    -e 'if (count of windows) > 0 then' \
    -e 'do script cmd in window 1' \
    -e 'else' \
    -e 'do script cmd' \
    -e 'end if' \
    -e 'end if' \
    -e 'activate' \
    -e 'end tell' \
    -e 'end run' || { echo "Could not create the app $NAME." >&2; exit 1; }
  mdimport "$APP" 2>/dev/null
  echo "Created: $APP"
done

echo
echo "Done. Press Cmd+Space, type \"RecorderAS\", press Enter."
echo "On first start macOS asks whether the app may control Terminal: allow it."
echo
echo "Keyboard shortcut: Shortcuts app > new shortcut > action \"Open App\" > RecorderAS,"
echo "then assign a keyboard shortcut in its details."
