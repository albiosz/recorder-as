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
echo "${BOLD}Installation for transcription${RESET}"
echo

# 1) Homebrew vorhanden?
if ! command -v brew >/dev/null 2>&1; then
  echo "${RED}Homebrew is not installed.${RESET}"
  echo "Install it first with this command (also shown on https://brew.sh):"
  echo
  echo '  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  echo
  echo "Then start this file again."
  echo
  read -r -p "Press Enter to quit ..."
  exit 1
fi

# 2) Programme installieren (überspringt, was schon da ist)
echo "Installing ffmpeg and whisper-cpp ..."
echo
if ! brew install ffmpeg whisper-cpp; then
  echo
  echo "${RED}The installation failed. See the error message above.${RESET}"
  read -r -p "Press Enter to quit ..."
  exit 1
fi

# 3) Modellordner anlegen
mkdir -p "$MODEL_DIR"

echo
echo "${GREEN}The tools are installed.${RESET}"
echo

# 4) Modell prüfen und deutlich darauf hinweisen
if [[ -f "$MODEL" ]]; then
  echo "${GREEN}Model found: $MODEL${RESET}"
  echo "All set. You can now use __Transkribieren.command."
else
  echo "${RED}============================================================${RESET}"
  echo "${RED} IMPORTANT: The model is still missing!${RESET}"
  echo "${RED} Transcription does NOT work without the model.${RESET}"
  echo "${RED}${RESET}"
  echo "${RED} Copy this file from your other Mac to exactly this place:${RESET}"
  echo "${RED}${RESET}"
  echo "${RED}   $MODEL${RESET}"
  echo "${RED}${RESET}"
  echo "${RED} (The folder already exists. The file name must be exactly this.)${RESET}"
  echo "${RED}============================================================${RESET}"
  echo
  echo "Optional but recommended (skips silence): also copy"
  echo "  $VAD"
fi

echo
open "$MODEL_DIR" 2>/dev/null
read -r -p "Press Enter to quit ..."
