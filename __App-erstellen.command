#!/usr/bin/env bash
# __App-erstellen.command – legt kleine Starter-Apps an ("Aufnehmen" und "Record"),
# damit du die Aufnahme per Spotlight (Cmd+Leertaste) oder Tastenkürzel starten kannst.
#
# Warum nötig: Spotlight/Siri dürfen .command-Dateien nicht direkt im Terminal öffnen
# ("Siri ist nicht erlaubt, Dokumente in Terminal zu öffnen"). Eine App darf das,
# nachdem du ihr einmal erlaubt hast, das Terminal zu steuern.
#
# Die Apps zeigen auf __Aufnehmen.command in DIESEM Ordner. Verschiebst du den
# Ordner, diese Datei einfach noch einmal starten.

HERE="$(cd "$(dirname "$0")" && pwd)"
TARGET="$HERE/__Aufnehmen.command"
APP_DIR="${APP_ORDNER:-$HOME/Applications}"

if [[ ! -f "$TARGET" ]]; then
  echo "__Aufnehmen.command nicht gefunden in $HERE" >&2
  read -r -p "Enter drücken zum Beenden ..."
  exit 1
fi

mkdir -p "$APP_DIR"

# Pfad für AppleScript-Text vorbereiten (Backslash und Anführungszeichen maskieren)
ESC="${TARGET//\\/\\\\}"; ESC="${ESC//\"/\\\"}"

# Läuft das Terminal noch nicht, öffnet es beim Start selbst ein leeres Fenster.
# Dann benutzen wir dieses, statt ein zweites zu öffnen.
for NAME in Aufnehmen Record; do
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
    -e 'end run' || { echo "App $NAME konnte nicht erstellt werden." >&2; exit 1; }
  mdimport "$APP" 2>/dev/null
  echo "Erstellt: $APP"
done

echo
echo "Fertig. Cmd+Leertaste, dann \"Aufnehmen\" oder \"Record\" tippen, Enter."
echo "Beim ersten Start fragt macOS, ob die App das Terminal steuern darf: Erlauben."
echo
echo "Tastenkürzel: Kurzbefehle-App > neuer Kurzbefehl > Aktion \"App öffnen\" > Aufnehmen,"
echo "dann in den Details ein Tastenkürzel vergeben."
