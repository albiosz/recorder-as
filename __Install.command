#!/usr/bin/env bash
# __Install.command – double-click, installs everything for __Transcribe.command
# (ffmpeg + whisper-cpp via Homebrew). The model is NOT downloaded:
# copy it from another Mac or use __Models.command.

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

# 1) Is Homebrew there?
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

# 2) Install the tools (skips what is already there)
echo "Installing ffmpeg and whisper-cpp ..."
echo
if ! brew install ffmpeg whisper-cpp; then
  echo
  echo "${RED}The installation failed. See the error message above.${RESET}"
  read -r -p "Press Enter to quit ..."
  exit 1
fi

# 3) Create the model folder
mkdir -p "$MODEL_DIR"

echo
echo "${GREEN}The tools are installed.${RESET}"
echo

# 4) Check for the model and point it out clearly
if [[ -f "$MODEL" ]]; then
  echo "${GREEN}Model found: $MODEL${RESET}"
  echo "All set. You can now use __Transcribe.command."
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
