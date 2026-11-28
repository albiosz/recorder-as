#!/usr/bin/env bash
# __Transkribieren.command – Doppelklick, Datei auswählen, fertig.
# Alles in einer Datei: kein zusätzliches Skript nötig.
# Das Ergebnis heißt wie die Eingabedatei, nur mit .txt, und liegt daneben.
#
# Voraussetzungen (einmalig, siehe Fehlermeldungen unten):
#   brew install ffmpeg whisper-cpp
#   Modell: ~/whisper/ggml-large-v3.bin
# Nichts wird hochgeladen, alles läuft lokal auf dem Mac.

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
MY_TTY="$(tty)"

# Modell: Umgebungsvariable > Datei ~/whisper/default-model (setzt __Modelle.command) > large-v3
DEFAULT_FILE="$HOME/whisper/default-model"
if [[ -n "${WHISPER_MODEL:-}" ]]; then
  MODEL="$WHISPER_MODEL"
elif [[ -s "$DEFAULT_FILE" ]]; then
  MODEL="$HOME/whisper/$(head -n 1 "$DEFAULT_FILE" | tr -d '\r\n')"
else
  MODEL="$HOME/whisper/ggml-large-v3.bin"
fi
VAD_MODEL="${WHISPER_VAD_MODEL:-$HOME/whisper/ggml-silero-v5.1.2.bin}"

# Hilfsfunktionen für die Fortschrittsanzeige
fmt_time() {   # Sekunden -> "1 Std 05 Min" / "4 Min 12 s" / "35 s"
  local s="$1"
  if (( s >= 3600 )); then printf '%d h %02d min' $((s / 3600)) $((s % 3600 / 60))
  elif (( s >= 60 )); then printf '%d min %02d s' $((s / 60)) $((s % 60))
  else printf '%d s' "$s"; fi
}
progress_bar() {   # Prozent -> [######....]
  local p="$1" w=20 filled i out=""
  filled=$(( p * w / 100 ))
  for ((i = 0; i < w; i++)); do
    if (( i < filled )); then out="$out#"; else out="$out."; fi
  done
  printf '[%s]' "$out"
}

# ---------------------------------------------------------------
# Transkription: transkribiere <datei> <sprache: auto|de|en> <zeitmarken: 1|0>
# ---------------------------------------------------------------
transkribiere() {
  local INPUT="$1" LANG_CODE="${2:-auto}" TIMES="${3:-1}"

  if [[ ! -f "$INPUT" ]]; then
    echo "File not found: $INPUT" >&2
    return 1
  fi

  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "ffmpeg is missing. Install it with: brew install ffmpeg" >&2
    return 1
  fi

  # Je nach Version heißt das Programm whisper-cli oder whisper-cpp
  local WHISPER
  if command -v whisper-cli >/dev/null 2>&1; then
    WHISPER=whisper-cli
  elif command -v whisper-cpp >/dev/null 2>&1; then
    WHISPER=whisper-cpp
  else
    echo "whisper.cpp is missing. Install it with: brew install whisper-cpp" >&2
    return 1
  fi

  if [[ ! -f "$MODEL" ]]; then
    echo "Model not found: $MODEL" >&2
    echo "Download it with:" >&2
    echo "  mkdir -p ~/whisper && curl -L -o ~/whisper/ggml-large-v3.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin" >&2
    return 1
  fi

  # Ausgabe: gleicher Ordner, gleicher Name, Endung .txt
  local DIR NAME BASE OUT_PREFIX TMP_WAV
  DIR="$(cd "$(dirname "$INPUT")" && pwd)"
  NAME="$(basename "$INPUT")"
  BASE="${NAME%.*}"
  OUT_PREFIX="$DIR/$BASE"

  TMP_WAV="$(mktemp -t transkript).wav"

  echo "1/2 Converting audio ..."
  if ! ffmpeg -y -loglevel error -i "$INPUT" -ar 16000 -ac 1 -c:a pcm_s16le "$TMP_WAV"; then
    rm -f "$TMP_WAV"
    return 1
  fi

  # -mc 0: Whisper nutzt den vorherigen Text nicht als Kontext.
  #        Das verhindert Endlos-Wiederholungen ("Ja, genau. Ja, genau. ...").
  # -sns:  unterdrückt Geräusch-Tokens wie [Musik] oder (Applaus)
  local EXTRA_ARGS=(-mc 0 -sns)

  # Optional: Sprach-Erkennung (VAD) überspringt Stille und Rauschen.
  if [[ -f "$VAD_MODEL" ]]; then
    EXTRA_ARGS+=(--vad --vad-model "$VAD_MODEL")
    echo "(VAD is active)"
  fi

  echo "2/2 Transcribing (language: $LANG_CODE) ... this can take a while."
  # Die .txt-Datei von Whisper hat nie Zeitmarken. Mit Zeitmarken schreiben wir
  # deshalb WebVTT und machen daraus selbst die Textdatei.
  local FORMAT_ARGS=(-otxt)
  [[ "$TIMES" == 1 ]] && FORMAT_ARGS=(-ovtt)
  # Fortschritt: Whisper meldet den Fortschritt (-pp) auf stderr. Wir zeigen daraus
  # Balken, Prozent und eine Restzeit-Schätzung. Alle Meldungen landen im Log und
  # werden nur bei einem Fehler angezeigt.
  local LOG RC START="" FIRST_P=0 DUR=""
  LOG="$(mktemp -t transkript-log)"
  DUR="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$TMP_WAV" 2>/dev/null | cut -d. -f1)"
  [[ -n "$DUR" ]] && echo "Length of the recording: $(fmt_time "$DUR")"
  "$WHISPER" -m "$MODEL" -l "$LANG_CODE" -f "$TMP_WAV" "${FORMAT_ARGS[@]}" -of "$OUT_PREFIX" -nt -pp "${EXTRA_ARGS[@]}" 2>&1 >/dev/null \
    | tee "$LOG" \
    | while IFS= read -r line; do
        if [[ "$line" =~ progress\ =\ +([0-9]+)% ]]; then
          local p="${BASH_REMATCH[1]}" now el eta msg cols
          (( p > 100 )) && p=100   # mit VAD meldet Whisper manchmal mehr als 100%
          now="$(date +%s)"
          [[ -z "$START" ]] && { START="$now"; FIRST_P="$p"; }
          el=$((now - START))
          msg="$(progress_bar "$p") $p%"
          if (( p > FIRST_P && el > 0 )); then
            eta=$(( el * (100 - p) / (p - FIRST_P) ))
            msg="$msg  left: about $(fmt_time "$eta")"
          else
            msg="$msg  left: estimating ..."
          fi
          msg="$msg  (elapsed $(fmt_time "$el"))"
          # Zeile nie länger als das Fenster, sonst bricht sie um und \r überschreibt sie nicht mehr
          cols="$(stty size </dev/tty 2>/dev/null | cut -d" " -f2)"; [[ "$cols" -gt 10 ]] 2>/dev/null || cols=80
          printf "\r\033[K%s" "${msg:0:$((cols - 1))}"
        fi
      done
  RC=${PIPESTATUS[0]}
  echo
  if [[ $RC -ne 0 ]]; then
    echo "Whisper error message (last lines):" >&2
    tail -n 15 "$LOG" >&2
  fi
  rm -f "$LOG"

  # VTT -> Text:  "00:12:34.000 --> 00:12:40.000" + "Text"  ->  "[00:12:34] Text"
  if [[ "$TIMES" == 1 ]]; then
    if [[ $RC -eq 0 && -f "$OUT_PREFIX.vtt" ]]; then
      awk '/ --> / { t = substr($1, 1, 8); next }
           /^WEBVTT/ || /^[[:space:]]*$/ { next }
           { sub(/^ +/, ""); print "[" t "] " $0 }' "$OUT_PREFIX.vtt" > "$OUT_PREFIX.txt"
      RC=$?
    fi
    rm -f "$OUT_PREFIX.vtt"
  fi

  rm -f "$TMP_WAV"
  return $RC
}

# Startordner der Dateiauswahl: $AUFNAHMEN_ORDNER, sonst ~/Aufnahmen, sonst der Ordner dieser Datei
START_DIR="${AUFNAHMEN_ORDNER:-$HOME/Aufnahmen}"
[[ -d "$START_DIR" ]] || START_DIR="$HERE"

# 1) Datei: als Argument übergeben (z. B. von __Aufnehmen.command) oder im Mac-Fenster auswählen
FILE="${1:-}"
if [[ -z "$FILE" ]]; then
  FILE="$(osascript - "$START_DIR" <<'EOF' 2>/dev/null
on run argv
  POSIX path of (choose file with prompt "Choose an audio or video file" default location (POSIX file (item 1 of argv) as alias))
end run
EOF
)" || exit 0
fi
[[ -z "$FILE" ]] && exit 0

# 2) Einstellungen in EINEM Fenster: Sprache und Modell (Standard ist vorausgewählt)
DEFAULT_NAME="$(basename "$MODEL")"
ARGS=("$DEFAULT_NAME")
if [[ -n "${WHISPER_MODEL:-}" ]]; then
  ARGS+=("$DEFAULT_NAME|$DEFAULT_NAME  ·  (set by WHISPER_MODEL)")
else
  for f in "$HOME/whisper"/ggml-*.bin; do
    [[ -f "$f" ]] || continue
    n="$(basename "$f")"
    [[ "$n" == ggml-silero-* ]] && continue    # VAD-Modell, kein Sprachmodell
    size="$(awk -v b="$(stat -f%z "$f")" 'BEGIN{ if (b>=1073741824) printf "%.1f GB", b/1073741824; else printf "%.0f MB", b/1048576 }')"
    label="$n  ·  $size"
    [[ "$n" == "$DEFAULT_NAME" ]] && label="$label  ·  default"
    ARGS+=("$n|$label")
  done
  # Kein Modell installiert: Eintrag trotzdem zeigen, die Fehlermeldung kommt beim Start
  (( ${#ARGS[@]} < 2 )) && ARGS+=("$DEFAULT_NAME|$DEFAULT_NAME  ·  (not installed)")
fi

RESULT="$(osascript -l JavaScript - "${ARGS[@]}" <<'EOF' 2>/dev/null
ObjC.import("AppKit");
function run(argv) {
  var defName = argv[0];
  var entries = argv.slice(1).map(function (s) { var i = s.indexOf("|"); return { name: s.slice(0, i), label: s.slice(i + 1) }; });
  var app = $.NSApplication.sharedApplication;
  app.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
  app.activateIgnoringOtherApps(true);

  var alert = $.NSAlert.alloc.init;
  alert.messageText = "Transcribe";
  alert.informativeText = "Settings for this recording:";
  alert.addButtonWithTitle("Start");
  alert.addButtonWithTitle("Cancel");

  var W = 380, H = 96;
  var view = $.NSView.alloc.initWithFrame($.NSMakeRect(0, 0, W, H));
  function label(text, y) {
    var t = $.NSTextField.labelWithString(text);
    t.frame = $.NSMakeRect(0, y + 3, 70, 20);
    view.addSubview(t);
  }
  function popup(items, y) {
    var p = $.NSPopUpButton.alloc.initWithFramePullsDown($.NSMakeRect(75, y, W - 75, 26), false);
    items.forEach(function (i) { p.addItemWithTitle(i); });
    view.addSubview(p);
    return p;
  }
  label("Language:", 68);
  var langs = ["Automatic", "English", "German", "Polish"];
  var langPop = popup(langs, 66);
  label("Model:", 36);
  var modelPop = popup(entries.map(function (e) { return e.label; }), 34);
  var idx = entries.map(function (e) { return e.name; }).indexOf(defName);
  if (idx >= 0) modelPop.selectItemAtIndex(idx);
  if (entries.length < 2) modelPop.enabled = false;
  var cb = $.NSButton.checkboxWithTitleTargetAction("Timestamps in the text (e.g. [00:12:34])", null, null);
  cb.frame = $.NSMakeRect(75, 4, W - 75, 22);
  cb.state = 1;
  view.addSubview(cb);

  alert.accessoryView = view;
  alert.window.level = 3; // Fenster bleibt im Vordergrund
  if (alert.runModal != $.NSAlertFirstButtonReturn) return "";
  return langs[langPop.indexOfSelectedItem] + "\t" + entries[modelPop.indexOfSelectedItem].name + "\t" + (cb.state == 1 ? 1 : 0);
}
EOF
)"
[[ -z "$RESULT" ]] && exit 0   # Abbrechen
CHOICE="${RESULT%%$'\t'*}"
REST="${RESULT#*$'\t'}"
MODEL_NAME="${REST%%$'\t'*}"
TIMES="${REST#*$'\t'}"
case "$CHOICE" in
  Automatic) LANG_CODE=auto ;;
  English)   LANG_CODE=en ;;
  German)    LANG_CODE=de ;;
  Polish)    LANG_CODE=pl ;;
  *) exit 0 ;;
esac
[[ -z "${WHISPER_MODEL:-}" ]] && MODEL="$HOME/whisper/$MODEL_NAME"

# 3) Transkribieren (Fortschritt siehst du in diesem Fenster)
clear
echo "File:     $FILE"
echo "Language: $CHOICE"
echo "Model:    $(basename "$MODEL")"
[[ "$TIMES" == 1 ]] && echo "Timestamps: yes" || echo "Timestamps: no"
echo

if transkribiere "$FILE" "$LANG_CODE" "$TIMES"; then
  OUT="${FILE%.*}.txt"
  ANSWER="$(osascript -e 'on run argv' -e 'activate' -e 'display dialog "Done!" & return & return & item 1 of argv buttons {"OK", "Show in Finder"} default button "OK"' -e 'end run' "$(basename "$OUT")" 2>/dev/null)"
  if [[ "$ANSWER" == *"Show in Finder"* ]]; then
    open -R "$OUT"
  fi
  # Terminal-Fenster schließen (nur dieses eine, erkannt am tty)
  nohup osascript -e "tell application \"Terminal\" to close (every window whose tty of selected tab is \"$MY_TTY\")" >/dev/null 2>&1 &
  disown
  exit 0
else
  osascript -e 'display dialog "The transcription failed. The error message is in the Terminal window." buttons {"OK"} default button "OK" with icon stop' >/dev/null
  exit 1
fi
