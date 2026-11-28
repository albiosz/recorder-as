#!/usr/bin/env bash
# __Modelle.command – Whisper-Modelle ansehen, installieren und als Standard setzen.
# Doppelklick: zeigt alle Modelle von https://huggingface.co/ggerganov/whisper.cpp,
# lädt das gewählte nach ~/whisper und merkt es sich als Standard für
# __Transkribieren.command (Datei ~/whisper/default-model).

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
MY_TTY="$(tty)"

MODEL_DIR="$HOME/whisper"
DEFAULT_FILE="$MODEL_DIR/default-model"
API="https://huggingface.co/api/models/ggerganov/whisper.cpp/tree/main?expand=true"
BASE_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main"

RED=$'\033[1;31m'; GREEN=$'\033[1;32m'; BOLD=$'\033[1m'; RESET=$'\033[0m'

close_window() {
  nohup osascript -e "tell application \"Terminal\" to close (every window whose tty of selected tab is \"$MY_TTY\")" >/dev/null 2>&1 &
  disown
}
fail() {
  echo "${RED}$1${RESET}" >&2
  osascript -e 'display dialog "That did not work. The error message is in the Terminal window." buttons {"OK"} default button "OK" with icon stop' >/dev/null 2>&1
  exit 1
}
human() { # Bytes -> "1.5 GB"
  awk -v b="$1" 'BEGIN{ if (b>=1073741824) printf "%.1f GB", b/1073741824; else printf "%.0f MB", b/1048576 }'
}

describe() { # Kurzbeschreibung aus dem Modellnamen ableiten
  local n="${1#ggml-}"; n="${n%.bin}"
  local base="$n" extra=""
  [[ "$base" == *-q5_* ]] && { extra="$extra, compressed (smaller, slightly less accurate)"; base="${base%-q5_*}"; }
  [[ "$base" == *-q8_0 ]] && { extra="$extra, lightly compressed (almost the same quality)"; base="${base%-q8_0}"; }
  [[ "$base" == *.en ]] && { extra="$extra, English only"; base="${base%.en}"; }
  local d
  case "$base" in
    tiny)            d="very fast but inaccurate (mainly for tests)" ;;
    base)            d="fast, basic quality" ;;
    small)           d="good balance for clear recordings" ;;
    medium)          d="accurate but noticeably slower" ;;
    large-v1)        d="very accurate, slow (outdated)" ;;
    large-v2)        d="very accurate, slow (predecessor of v3)" ;;
    large-v3-turbo)  d="almost as accurate as large-v3, much faster: best balance" ;;
    large-v3)        d="best accuracy, slow" ;;
    *)               d="new model (no description yet)" ;;
  esac
  echo "$d$extra"
}

mkdir -p "$MODEL_DIR"
clear
echo "${BOLD}Whisper models${RESET}"
echo "Asking Hugging Face for the current model list ..."

# Liste holen: Name <TAB> Bytes <TAB> Datum (neueste zuerst)
LIST="$(curl -fsS "$API" | osascript -l JavaScript -e '
ObjC.import("Foundation");
var d=$.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
var a=JSON.parse($.NSString.alloc.initWithDataEncoding(d,4).js);
a.filter(function(f){return /^ggml-.*\.bin$/.test(f.path)})
 .sort(function(x,y){var dx=x.lastCommit.date,dy=y.lastCommit.date; if(dx!==dy) return dy<dx?-1:1; return x.path<y.path?-1:1})
 .map(function(f){return f.path+"\t"+f.size+"\t"+f.lastCommit.date.slice(0,10)}).join("\n")' 2>/dev/null)"
[[ -z "$LIST" ]] && fail "Could not load the model list (internet connection? is Hugging Face reachable?)."

# aktueller Standard
CURRENT="ggml-large-v3.bin"
[[ -s "$DEFAULT_FILE" ]] && CURRENT="$(head -n 1 "$DEFAULT_FILE" | tr -d '\r\n')"

# Auswahl-Liste für das Mac-Fenster bauen
ITEMS=""
while IFS=$'\t' read -r NAME SIZE DATE; do
  LABEL="$NAME  ·  $(human "$SIZE")  ·  $(describe "$NAME")  ·  $DATE"
  [[ -f "$MODEL_DIR/$NAME" ]] && LABEL="$LABEL  ·  installed"
  [[ "$NAME" == "$CURRENT" ]] && LABEL="$LABEL  ·  DEFAULT"
  ITEMS="$ITEMS\"$LABEL\", "
done <<< "$LIST"
ITEMS="{${ITEMS%, }}"

PICK="$(osascript -e "choose from list $ITEMS with prompt \"Choose a model (newest first). Current default: $CURRENT\" with title \"Whisper models\"" 2>/dev/null)"
[[ -z "$PICK" || "$PICK" == "false" ]] && exit 0
NAME="${PICK%%  ·  *}"
SIZE="$(awk -F'\t' -v n="$NAME" '$1==n{print $2}' <<< "$LIST")"
TARGET="$MODEL_DIR/$NAME"

# Herunterladen, falls nötig
if [[ -f "$TARGET" ]]; then
  echo "$NAME is already installed."
else
  ANSWER="$(osascript -e "display dialog \"Download $NAME?\" & return & \"Size: $(human "$SIZE")\" buttons {\"Cancel\", \"Download\"} default button \"Download\"" 2>/dev/null)" || exit 0
  [[ "$ANSWER" != *"Download"* ]] && exit 0

  echo
  echo "Downloading $NAME ($(human "$SIZE")) to $MODEL_DIR ..."
  # .part-Datei: ein abgebrochener Download wird beim nächsten Mal fortgesetzt
  if ! curl -fL -C - --progress-bar -o "$TARGET.part" "$BASE_URL/$NAME"; then
    fail "Download failed. Start again and it will resume."
  fi
  GOT="$(stat -f%z "$TARGET.part")"
  if [[ "$GOT" != "$SIZE" ]]; then
    fail "The file has the wrong size ($GOT instead of $SIZE bytes). It is kept as .part. Start again."
  fi
  mv "$TARGET.part" "$TARGET"
  echo "${GREEN}Downloaded: $TARGET${RESET}"
fi

# Als Standard setzen?
if [[ "$NAME" == "$CURRENT" ]]; then
  MSG="$NAME is already the default."
else
  ANSWER="$(osascript -e "display dialog \"Use $NAME as the default for transcription?\" buttons {\"No\", \"Set as default\"} default button \"Set as default\"" 2>/dev/null)" || ANSWER=""
  if [[ "$ANSWER" == *"Set as default"* ]]; then
    printf '%s\n' "$NAME" > "$DEFAULT_FILE"
    MSG="$NAME is now the default."
  else
    MSG="$NAME is installed, the default stays $CURRENT."
  fi
fi

echo "${GREEN}$MSG${RESET}"
osascript -e "display dialog \"Done!\" & return & return & \"$MSG\" buttons {\"OK\"} default button \"OK\"" >/dev/null 2>&1
close_window
exit 0
