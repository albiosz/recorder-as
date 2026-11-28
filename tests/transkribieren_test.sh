# __Transkribieren.command mit nachgemachtem whisper und beantworteten Dialogen.
prepare() {
  install_script __Transkribieren.command
  mkdir -p "$HOME/whisper" "$HOME/Aufnahmen"
  : > "$HOME/whisper/ggml-large-v3.bin"
  : > "$HOME/whisper/ggml-large-v3-turbo.bin"
  INPUT="$HOME/Aufnahmen/Besprechung mit \"Zitat\" 1.wav"
  make_tone "$INPUT" 1
  export STUB_SETTINGS='Automatic\tggml-large-v3.bin\t1'
  stub whisper-cli <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "$CALLS/whisper_args"
fmt=""; out=""
while [[ $# -gt 0 ]]; do case "$1" in -ovtt) fmt=vtt ;; -otxt) fmt=txt ;; -of) out="$2"; shift ;; esac; shift; done
echo "whisper_print_progress_callback: progress =  50%" >&2
[[ -n "$STUB_WHISPER_FAIL" ]] && { echo "kaputtes Modell" >&2; exit 3; }
echo "whisper_print_progress_callback: progress = 130%" >&2
if [[ $fmt == vtt ]]; then printf 'WEBVTT\n\n00:00:01.000 --> 00:00:04.000\n Hallo Welt.\n\n00:12:34.500 --> 00:12:40.000\n Zweiter Satz.\n' > "$out.vtt"
else printf ' Hallo Welt.\n' > "$out.txt"; fi
STUB
}
run_app() { LC_ALL=C /bin/bash "$APP/__Transkribieren.command" "$@" > "$SANDBOX/out" 2>&1; }
arg_after() { awk -v f="$1" 'found{print; exit} $0==f{found=1}' "$CALLS/whisper_args"; }
transcript() { cat "${INPUT%.*}.txt"; }

test_transcript_with_timestamps_next_to_recording() {
  prepare; run_app "$INPUT" || fail "$(cat "$SANDBOX/out")"
  assert_eq "$(transcript)" $'[00:00:01] Hallo Welt.\n[00:12:34] Zweiter Satz.'
  assert_no_file "${INPUT%.*}.vtt"
  wait_for_file "$CALLS/window_closed" || fail "Terminal-Fenster wird nicht geschlossen"
}
test_transcript_without_timestamps() {
  prepare; export STUB_SETTINGS='Automatic\tggml-large-v3.bin\t0'; run_app "$INPUT" || fail "$(cat "$SANDBOX/out")"
  assert_eq "$(transcript)" " Hallo Welt."
}
test_language_choice_is_passed_to_whisper() {
  prepare
  local pair; for pair in Automatic:auto English:en German:de Polish:pl; do
    export STUB_SETTINGS="${pair%:*}"'\tggml-large-v3.bin\t1'; run_app "$INPUT" || fail "$(cat "$SANDBOX/out")"
    assert_eq "$(arg_after -l)" "${pair#*:}" "language ${pair%:*}"
  done
}
test_chosen_model_is_used() {
  prepare; export STUB_SETTINGS='Automatic\tggml-large-v3-turbo.bin\t1'; run_app "$INPUT" || fail "$(cat "$SANDBOX/out")"
  assert_eq "$(arg_after -m)" "$HOME/whisper/ggml-large-v3-turbo.bin"
}
test_default_model_file_is_preselected() {
  prepare; echo ggml-large-v3-turbo.bin > "$HOME/whisper/default-model"; run_app "$INPUT"
  assert_eq "$(head -n 1 "$CALLS/settings_args")" "ggml-large-v3-turbo.bin"
}
test_settings_list_models_but_not_the_vad_model() {
  prepare; : > "$HOME/whisper/ggml-silero-v5.1.2.bin"; run_app "$INPUT"
  local args; args="$(cat "$CALLS/settings_args")"
  assert_contains "$args" "ggml-large-v3-turbo.bin|"
  assert_not_contains "$args" "silero"
}
test_vad_is_used_only_when_installed() {
  prepare; run_app "$INPUT"; assert_not_contains "$(cat "$CALLS/whisper_args")" "--vad"
  : > "$HOME/whisper/ggml-silero-v5.1.2.bin"; run_app "$INPUT"
  assert_eq "$(arg_after --vad-model)" "$HOME/whisper/ggml-silero-v5.1.2.bin"
}
test_missing_model_shows_error_and_keeps_window_open() {
  prepare; rm "$HOME/whisper/ggml-large-v3.bin"
  run_app "$INPUT" && fail "sollte fehlschlagen"
  assert_contains "$(cat "$SANDBOX/out")" "Model not found"
  assert_file "$CALLS/error_dialog"; sleep 0.3; assert_no_file "$CALLS/window_closed"
}
test_whisper_failure_shows_its_message_and_writes_no_transcript() {
  prepare; export STUB_WHISPER_FAIL=1
  run_app "$INPUT" && fail "sollte fehlschlagen"
  assert_contains "$(cat "$SANDBOX/out")" "kaputtes Modell"
  assert_no_file "${INPUT%.*}.txt"; sleep 0.3; assert_no_file "$CALLS/window_closed"
}
test_file_dialog_starts_in_recordings_folder() {
  prepare; export STUB_FILE=""; run_app || fail "Abbrechen soll ohne Fehler enden"
  assert_eq "$(cat "$CALLS/file_dialog_args")" "$HOME/Aufnahmen"
}
test_cancel_in_settings_does_nothing() {
  prepare; export STUB_SETTINGS=""; run_app "$INPUT" || fail "Abbrechen soll ohne Fehler enden"
  assert_no_file "$CALLS/whisper_args"
}
test_done_dialog_works_with_quotes_in_file_name() {
  prepare; run_app "$INPUT"
  assert_eq "$(cat "$CALLS/info_args")" "$(basename "${INPUT%.*}").txt"
}
test_progress_bar_is_ascii_and_capped() {
  prepare; run_app "$INPUT"
  local out; out="$(cat "$SANDBOX/out")"
  assert_contains "$out" "[##########..........] 50%"
  assert_contains "$out" "[####################] 100%"
  load_function __Transkribieren.command progress_bar
  assert_eq "$(progress_bar 0)" "[....................]"
}
test_automatic_is_preselected_and_polish_is_offered() {
  # Der erste Eintrag der Liste ist vorausgewählt (es gibt keine andere Vorauswahl)
  local src; src="$(cat "$REPO/__Transkribieren.command")"
  assert_contains "$src" 'var langs = ["Automatic", "English", "German", "Polish"];'
  assert_not_contains "$src" "langPop.selectItem"
}
test_time_format() {
  load_function __Transkribieren.command fmt_time
  assert_eq "$(fmt_time 35)" "35 s"; assert_eq "$(fmt_time 252)" "4 min 12 s"; assert_eq "$(fmt_time 3900)" "1 h 05 min"
}
