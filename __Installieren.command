#!/usr/bin/env bash
# __Installieren.command – Doppelklick, installiert alles für __Transkribieren.command
# (ffmpeg + whisper-cpp über Homebrew). Das Modell wird NICHT geladen,
# das kopierst du selbst von einem anderen Mac.

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

RED=$'\033[1;31m'
GREEN=$'\033[1;32m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

MODEL_DIR="$HOME/whisper"
MODEL="$MODEL_DIR/ggml-large-v3.bin"
VAD="$MODEL_DIR/ggml-silero-v5.1.2.bin"

clear
echo "${BOLD}Installation für Transkribieren${RESET}"
echo

# 1) Homebrew vorhanden?
if ! command -v brew >/dev/null 2>&1; then
  echo "${RED}Homebrew ist nicht installiert.${RESET}"
  echo "Installiere es zuerst mit diesem Befehl (steht auch auf https://brew.sh):"
  echo
  echo '  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  echo
  echo "Danach diese Datei noch einmal starten."
  echo
  read -r -p "Enter drücken zum Beenden ..."
  exit 1
fi

# 2) Programme installieren (überspringt, was schon da ist)
echo "Installiere ffmpeg und whisper-cpp ..."
echo
if ! brew install ffmpeg whisper-cpp; then
  echo
  echo "${RED}Die Installation ist fehlgeschlagen. Siehe Fehlermeldung oben.${RESET}"
  read -r -p "Enter drücken zum Beenden ..."
  exit 1
fi

# 3) Modellordner anlegen
mkdir -p "$MODEL_DIR"

echo
echo "${GREEN}Programme sind installiert.${RESET}"
echo

# 4) Modell prüfen und deutlich darauf hinweisen
if [[ -f "$MODEL" ]]; then
  echo "${GREEN}Modell gefunden: $MODEL${RESET}"
  echo "Alles bereit. Du kannst jetzt __Transkribieren.command benutzen."
else
  echo "${RED}============================================================${RESET}"
  echo "${RED} WICHTIG: Das Modell fehlt noch!${RESET}"
  echo "${RED} Ohne das Modell funktioniert das Transkribieren NICHT.${RESET}"
  echo "${RED}${RESET}"
  echo "${RED} Kopiere diese Datei vom anderen Mac an genau diesen Ort:${RESET}"
  echo "${RED}${RESET}"
  echo "${RED}   $MODEL${RESET}"
  echo "${RED}${RESET}"
  echo "${RED} (Ordner ist schon angelegt. Der Dateiname muss exakt so heißen.)${RESET}"
  echo "${RED}============================================================${RESET}"
  echo
  echo "Optional, aber empfohlen (überspringt Stille): kopiere auch"
  echo "  $VAD"
fi

echo
open "$MODEL_DIR" 2>/dev/null
read -r -p "Enter drücken zum Beenden ..."
