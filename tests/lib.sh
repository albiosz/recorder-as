# Gemeinsame Helfer. Läuft mit /bin/bash 3.2.
# Grundregel: Tests fassen NIE echte Nutzerdaten an (HOME ist umgebogen) und
# zeigen keine Fenster (osascript, open, Papierkorb sind Attrappen).
REPO="${REPO:-$(cd .. && pwd)}"

setup_sandbox() {
  SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/tr-test.XXXXXX")" || exit 1
  REAL_HOME="$HOME"
  export SANDBOX REAL_HOME HOME="$SANDBOX/home" STUBS="$SANDBOX/stubs" APP="$SANDBOX/app" CALLS="$SANDBOX/calls"
  export TERM=dumb
  mkdir -p "$HOME" "$STUBS" "$APP" "$CALLS" "$SANDBOX/trash"
  make_default_stubs
}
cleanup_sandbox() { [[ "$SANDBOX" == */tr-test.* ]] && rm -rf "$SANDBOX"; }

fail() { echo "FEHLER: $*"; exit 1; }
skip() { echo "$*"; exit 77; }
assert_eq() { [[ "$1" == "$2" ]] || fail "${3:-Werte verschieden}: erwartet '$2', bekommen '$1'"; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "'$2' fehlt in: $1"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "'$2' sollte nicht vorkommen in: $1"; }
assert_file() { [[ -f "$1" ]] || fail "Datei fehlt: $1"; }
assert_no_file() { [[ ! -e "$1" ]] || fail "Sollte nicht existieren: $1"; }
wait_for_file() { local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [[ -e "$1" ]] && return 0; sleep 0.1; done; return 1; }

stub() { cat > "$STUBS/$1"; chmod +x "$STUBS/$1"; }

make_default_stubs() {
  # osascript: beantwortet Dialoge aus STUB_*-Variablen. Skripte werden vorher mit
  # osacompile geprüft, damit Syntaxfehler (z. B. durch Anführungszeichen) auffallen.
  stub osascript <<'STUB'
#!/bin/bash
all="$*"
# reines JSON-Parsen (ohne Oberfläche) darf das echte osascript machen
[[ "$all" == *NSFileHandle* ]] && exec /usr/bin/osascript "$@"
if [[ "$all" == *"to close (every window"* ]]; then touch "$CALLS/window_closed"; exit 0; fi
script=""; args=(); lang=AppleScript
while [[ $# -gt 0 ]]; do
  case "$1" in
    -e) script="$script$2"$'\n'; shift ;;
    -l) lang="$2"; shift ;;
    -) script="$(cat)" ;;
    *) args+=("$1") ;;
  esac
  shift
done
printf '%s\n' "$script" > "$CALLS/last_script"
printf '%s\n' "$script" >> "$CALLS/all_scripts"
if ! /usr/bin/osacompile -l "$lang" -o "$CALLS/compiled.scpt" "$CALLS/last_script" 2>>"$CALLS/script_errors"; then exit 1; fi
case "$script" in
  *"choose file"*)
    printf '%s\n' "${args[@]}" > "$CALLS/file_dialog_args"
    [[ -n "$STUB_FILE" ]] || exit 1; echo "$STUB_FILE" ;;
  *NSAlert*)
    printf '%s\n' "${args[@]}" > "$CALLS/settings_args"
    printf '%b\n' "$STUB_SETTINGS" ;;
  *"choose from list"*) echo "${STUB_PICK:-false}" ;;
  *"Aufnahme gespeichert"*)
    printf '%s\n' "${args[@]}" > "$CALLS/done_args"
    echo "button returned:${STUB_DONE:-Behalten}" ;;
  *"herunterladen?"*) echo "button returned:${STUB_DOWNLOAD:-Herunterladen}" ;;
  *"als Standard"*) echo "button returned:${STUB_DEFAULT:-Als Standard setzen}" ;;
  *"nicht geklappt"*) touch "$CALLS/error_dialog" ;;
  *) printf '%s\n' "${args[@]}" > "$CALLS/info_args"; echo "button returned:OK" ;;
esac
exit 0
STUB
  stub open <<'STUB'
#!/bin/bash
echo "$*" >> "$CALLS/open"
STUB
  stub trash <<'STUB'
#!/bin/bash
mv "$1" "$SANDBOX/trash/"
STUB
}

# Kopie eines Skripts in die Sandbox. NUR in der Kopie werden die Attrappen vorne in
# den PATH gesetzt und /usr/bin/trash ersetzt. Bricht ab, wenn das nicht gelingt.
install_script() {
  local name="$1" path_dirs="${2:-/opt/homebrew/bin:/usr/local/bin:\$PATH}"
  sed -e "s|^export PATH=.*|export PATH=\"$STUBS:$path_dirs\"|" -e "s|/usr/bin/trash|$STUBS/trash|g" \
    "$REPO/$name" > "$APP/$name"
  grep -q "^export PATH=\"$STUBS:" "$APP/$name" || fail "$name hat keine 'export PATH'-Zeile; Test wäre nicht abgeschottet"
  chmod +x "$APP/$name"
}

# Eine Shell-Funktion aus einem Skript laden (ohne das Skript auszuführen)
load_function() {
  eval "$(awk -v start="$2() " 'index($0, start) == 1 {p=1; one = ($0 ~ /}[[:space:]]*(#.*)?$/ && $0 ~ /{.*;.*}/)} p {print} p && (one || /^}/) {p=0}' "$REPO/$1")"
  type "$2" >/dev/null 2>&1 || fail "Funktion $2 nicht gefunden in $1"
}

make_tone() {  # make_tone datei sekunden [frequenz]
  PATH="/opt/homebrew/bin:$PATH" ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=${3:-440}:duration=$2" "$1" || fail "ffmpeg kann $1 nicht erzeugen"
}
audio_seconds() { PATH="/opt/homebrew/bin:$PATH" ffmpeg -hide_banner -i "$1" -f null - 2>&1 | tr '\r' '\n' | sed -n 's/.*time=\([0-9:.]*\).*/\1/p' | tail -n 1 | awk -F: '{printf "%.2f", $1*3600+$2*60+$3}'; }
between() { awk -v v="$1" -v a="$2" -v b="$3" 'BEGIN{exit !(v>=a && v<=b)}' || fail "${4:-Wert} = $1, erwartet zwischen $2 und $3"; }
# Frequenz eines Sinustons über die Nulldurchgänge (Ausschnitt: ab Sekunde $2, $3 Sekunden)
tone_frequency() {
  PATH="/opt/homebrew/bin:$PATH" ffmpeg -hide_banner -ss "$2" -t "$3" -i "$1" -af "aformat=channel_layouts=mono:sample_rates=48000,astats" -f null - 2>&1 \
    | sed -n 's/.*Zero crossings rate: *//p' | tail -n 1 | awk '{printf "%.0f", $1*48000/2}'
}
holes() {  # Anzahl der Stille-Löcher > 50 ms im Ausschnitt
  PATH="/opt/homebrew/bin:$PATH" ffmpeg -hide_banner -ss "$2" -t "$3" -i "$1" -af "silencedetect=noise=-60dB:d=0.05" -f null - 2>&1 | grep -c "silence_start"
}
# Das eingebettete Swift-Programm als Datei
extract_swift() { ( eval "$(sed -n "/^read -r -d '' SWIFT_SRC/,/^SWIFT\$/p" "$REPO/__Aufnehmen.command")"; printf '%s\n' "$SWIFT_SRC" ) > "$1"; [[ -s "$1" ]] || fail "Swift-Quelltext nicht gefunden"; }
recorder_hash() { ( eval "$(sed -n "/^read -r -d '' SWIFT_SRC/,/^SWIFT\$/p" "$REPO/__Aufnehmen.command")"; printf '%s' "$SWIFT_SRC" | shasum | cut -c1-12 ); }
