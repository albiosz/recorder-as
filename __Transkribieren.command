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

# ---------------------------------------------------------------
# Transkription: transkribiere <datei> <sprache: auto|de|en>
# ---------------------------------------------------------------
transkribiere() {
  local INPUT="$1" LANG_CODE="${2:-auto}"

  if [[ ! -f "$INPUT" ]]; then
    echo "Datei nicht gefunden: $INPUT" >&2
    return 1
  fi

  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "ffmpeg fehlt. Installieren mit: brew install ffmpeg" >&2
    return 1
  fi

  # Je nach Version heißt das Programm whisper-cli oder whisper-cpp
  local WHISPER
  if command -v whisper-cli >/dev/null 2>&1; then
    WHISPER=whisper-cli
  elif command -v whisper-cpp >/dev/null 2>&1; then
    WHISPER=whisper-cpp
  else
    echo "whisper.cpp fehlt. Installieren mit: brew install whisper-cpp" >&2
    return 1
  fi

  if [[ ! -f "$MODEL" ]]; then
    echo "Modell nicht gefunden: $MODEL" >&2
    echo "Herunterladen mit:" >&2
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

  echo "1/2 Wandle Audio um ..."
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
    echo "(VAD ist aktiv)"
  fi

  echo "2/2 Transkribiere (Sprache: $LANG_CODE) ... das kann etwas dauern."
  "$WHISPER" -m "$MODEL" -l "$LANG_CODE" -f "$TMP_WAV" -otxt -of "$OUT_PREFIX" -nt "${EXTRA_ARGS[@]}"
  local RC=$?

  rm -f "$TMP_WAV"
  return $RC
}

# 1) Datei auswählen (Mac-Fenster, startet im Ordner dieser Datei)
FILE="$(osascript - "$HERE" <<'EOF' 2>/dev/null
on run argv
  POSIX path of (choose file with prompt "Audio- oder Videodatei auswählen" default location (POSIX file (item 1 of argv) as alias))
end run
EOF
)" || exit 0
[[ -z "$FILE" ]] && exit 0

# 2) Sprache auswählen
CHOICE="$(osascript -e 'choose from list {"Deutsch", "Englisch", "Automatisch"} with prompt "Sprache der Aufnahme:" default items {"Deutsch"}' 2>/dev/null)"
case "$CHOICE" in
  Deutsch)     LANG_CODE=de ;;
  Englisch)    LANG_CODE=en ;;
  Automatisch) LANG_CODE=auto ;;
  *) exit 0 ;;   # Abbrechen
esac

# 2b) Modell auswählen (Standard ist vorausgewählt, alle Modelle aus ~/whisper stehen zur Wahl)
if [[ -z "${WHISPER_MODEL:-}" ]]; then
  DEFAULT_NAME="$(basename "$MODEL")"
  ITEMS="" ; DEFAULT_LABEL="" ; COUNT=0
  for f in "$HOME/whisper"/ggml-*.bin; do
    [[ -f "$f" ]] || continue
    n="$(basename "$f")"
    [[ "$n" == ggml-silero-* ]] && continue    # VAD-Modell, kein Sprachmodell
    size="$(awk -v b="$(stat -f%z "$f")" 'BEGIN{ if (b>=1073741824) printf "%.1f GB", b/1073741824; else printf "%.0f MB", b/1048576 }')"
    label="$n  ·  $size"
    [[ "$n" == "$DEFAULT_NAME" ]] && { label="$label  ·  Standard"; DEFAULT_LABEL="$label"; }
    ITEMS="$ITEMS\"$label\", "
    COUNT=$((COUNT + 1))
  done
  if (( COUNT > 1 )); then
    DEFAULT_CLAUSE=""
    [[ -n "$DEFAULT_LABEL" ]] && DEFAULT_CLAUSE="default items {\"$DEFAULT_LABEL\"}"
    PICK="$(osascript -e "choose from list {${ITEMS%, }} with prompt \"Modell für die Transkription:\" $DEFAULT_CLAUSE" 2>/dev/null)"
    [[ -z "$PICK" || "$PICK" == "false" ]] && exit 0   # Abbrechen
    MODEL="$HOME/whisper/${PICK%%  ·  *}"
  fi
fi

# 3) Transkribieren (Fortschritt siehst du in diesem Fenster)
clear
echo "Datei:   $FILE"
echo "Sprache: $CHOICE"
echo "Modell:  $(basename "$MODEL")"
echo

if transkribiere "$FILE" "$LANG_CODE"; then
  OUT="${FILE%.*}.txt"
  ANSWER="$(osascript -e "display dialog \"Fertig!\" & return & return & \"$(basename "$OUT")\" buttons {\"OK\", \"Im Finder zeigen\"} default button \"OK\"" 2>/dev/null)"
  if [[ "$ANSWER" == *"Im Finder zeigen"* ]]; then
    open -R "$OUT"
  fi
  # Terminal-Fenster schließen (nur dieses eine, erkannt am tty)
  nohup osascript -e "tell application \"Terminal\" to close (every window whose tty of selected tab is \"$MY_TTY\")" >/dev/null 2>&1 &
  disown
  exit 0
else
  osascript -e 'display dialog "Das Transkribieren hat nicht geklappt. Die Fehlermeldung steht im Terminal-Fenster." buttons {"OK"} default button "OK" with icon stop' >/dev/null
  exit 1
fi
