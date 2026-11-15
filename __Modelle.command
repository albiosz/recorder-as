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
  osascript -e 'display dialog "Das hat nicht geklappt. Die Fehlermeldung steht im Terminal-Fenster." buttons {"OK"} default button "OK" with icon stop' >/dev/null 2>&1
  exit 1
}
human() { # Bytes -> "1.5 GB"
  awk -v b="$1" 'BEGIN{ if (b>=1073741824) printf "%.1f GB", b/1073741824; else printf "%.0f MB", b/1048576 }'
}

describe() { # Kurzbeschreibung aus dem Modellnamen ableiten
  local n="${1#ggml-}"; n="${n%.bin}"
  local base="$n" extra=""
  [[ "$base" == *-q5_* ]] && { extra="$extra, komprimiert (kleiner, minimal ungenauer)"; base="${base%-q5_*}"; }
  [[ "$base" == *-q8_0 ]] && { extra="$extra, leicht komprimiert (fast gleiche Qualität)"; base="${base%-q8_0}"; }
  [[ "$base" == *.en ]] && { extra="$extra, nur Englisch"; base="${base%.en}"; }
  local d
  case "$base" in
    tiny)            d="sehr schnell, aber ungenau (eher für Tests)" ;;
    base)            d="schnell, einfache Qualität" ;;
    small)           d="gute Balance für klare Aufnahmen" ;;
    medium)          d="genau, aber spürbar langsamer" ;;
    large-v1)        d="sehr genau, langsam (veraltet)" ;;
    large-v2)        d="sehr genau, langsam (Vorgänger von v3)" ;;
    large-v3-turbo)  d="fast so genau wie large-v3, deutlich schneller: beste Balance" ;;
    large-v3)        d="beste Genauigkeit, langsam" ;;
    *)               d="neues Modell (keine Beschreibung hinterlegt)" ;;
  esac
  echo "$d$extra"
}

mkdir -p "\$MODEL_DIR"\nclear
echo "${BOLD}Whisper-Modelle${RESET}"
echo "Frage Hugging Face nach der aktuellen Modell-Liste ..."

# Liste holen: Name <TAB> Bytes <TAB> Datum (neueste zuerst)
LIST="$(curl -fsS "$API" | osascript -l JavaScript -e '
ObjC.import("Foundation");
var d=$.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
var a=JSON.parse($.NSString.alloc.initWithDataEncoding(d,4).js);
a.filter(function(f){return /^ggml-.*\.bin$/.test(f.path)})
 .sort(function(x,y){var dx=x.lastCommit.date,dy=y.lastCommit.date; if(dx!==dy) return dy<dx?-1:1; return x.path<y.path?-1:1})
 .map(function(f){return f.path+"\t"+f.size+"\t"+f.lastCommit.date.slice(0,10)}).join("\n")' 2>/dev/null)"
[[ -z "$LIST" ]] && fail "Konnte die Modell-Liste nicht laden (Internet? Hugging Face erreichbar?)."

# aktueller Standard
CURRENT="ggml-large-v3.bin"
[[ -s "$DEFAULT_FILE" ]] && CURRENT="$(head -n 1 "$DEFAULT_FILE" | tr -d '\r\n')"

# Auswahl-Liste für das Mac-Fenster bauen
ITEMS=""
while IFS=$'\t' read -r NAME SIZE DATE; do
  LABEL="$NAME  ·  $(human "$SIZE")  ·  $(describe "$NAME")  ·  $DATE"
  [[ -f "$MODEL_DIR/$NAME" ]] && LABEL="$LABEL  ·  installiert"
  [[ "$NAME" == "$CURRENT" ]] && LABEL="$LABEL  ·  STANDARD"
  ITEMS="$ITEMS\"$LABEL\", "
done <<< "$LIST"
ITEMS="{${ITEMS%, }}"

PICK="$(osascript -e "choose from list $ITEMS with prompt \"Modell wählen (neueste oben). Aktueller Standard: $CURRENT\" with title \"Whisper-Modelle\"" 2>/dev/null)"
[[ -z "$PICK" || "$PICK" == "false" ]] && exit 0
NAME="${PICK%%  ·  *}"
SIZE="$(awk -F'\t' -v n="$NAME" '$1==n{print $2}' <<< "$LIST")"
TARGET="$MODEL_DIR/$NAME"

# Herunterladen, falls nötig
if [[ -f "$TARGET" ]]; then
  echo "$NAME ist schon installiert."
else
  ANSWER="$(osascript -e "display dialog \"$NAME herunterladen?\" & return & \"Größe: $(human "$SIZE")\" buttons {\"Abbrechen\", \"Herunterladen\"} default button \"Herunterladen\"" 2>/dev/null)" || exit 0
  [[ "$ANSWER" != *"Herunterladen"* ]] && exit 0

  echo
  echo "Lade $NAME ($(human "$SIZE")) nach $MODEL_DIR ..."
  # .part-Datei: ein abgebrochener Download wird beim nächsten Mal fortgesetzt
  if ! curl -fL -C - --progress-bar -o "$TARGET.part" "$BASE_URL/$NAME"; then
    fail "Download fehlgeschlagen. Noch einmal starten, er wird fortgesetzt."
  fi
  GOT="$(stat -f%z "$TARGET.part")"
  if [[ "$GOT" != "$SIZE" ]]; then
    fail "Die Datei hat die falsche Größe ($GOT statt $SIZE Bytes). Sie bleibt als .part liegen. Noch einmal starten."
  fi
  mv "$TARGET.part" "$TARGET"
  echo "${GREEN}Heruntergeladen: $TARGET${RESET}"
fi

# Als Standard setzen?
if [[ "$NAME" == "$CURRENT" ]]; then
  MSG="$NAME ist bereits der Standard."
else
  ANSWER="$(osascript -e "display dialog \"$NAME als Standard für das Transkribieren setzen?\" buttons {\"Nein\", \"Als Standard setzen\"} default button \"Als Standard setzen\"" 2>/dev/null)" || ANSWER=""
  if [[ "$ANSWER" == *"Als Standard setzen"* ]]; then
    printf '%s\n' "$NAME" > "$DEFAULT_FILE"
    MSG="$NAME ist jetzt der Standard."
  else
    MSG="$NAME ist installiert, der Standard bleibt $CURRENT."
  fi
fi

echo "${GREEN}$MSG${RESET}"
osascript -e "display dialog \"Fertig!\" & return & return & \"$MSG\" buttons {\"OK\"} default button \"OK\"" >/dev/null 2>&1
close_window
exit 0
