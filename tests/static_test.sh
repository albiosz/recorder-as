# Checks on the source: syntax, and deliberate decisions that must not regress.
code_of() { grep -vE '^[[:space:]]*(#|//)' "$REPO/$1"; }   # without comment lines

test_all_scripts_parse_with_bash_3_2() {
  local f; for f in "$REPO"/*.command "$REPO"/tests/*.sh; do /bin/bash -n "$f" || fail "syntax error: $f"; done
}
test_scripts_have_the_english_names() {
  assert_eq "$(cd "$REPO" && ls *.command | tr '\n' ' ')" "__Create-App.command __Install.command __Models.command __Record.command __Transcribe.command "
}
test_scripts_are_executable_and_set_path() {
  local f; for f in "$REPO"/__*.command; do
    [[ -x "$f" ]] || fail "not executable: $f"
    [[ "$f" == *__Create-App.command ]] && continue
    grep -q '^export PATH="/opt/homebrew/bin:/usr/local/bin:' "$f" || fail "Homebrew missing in PATH: $f"
  done
}
test_recorder_does_not_use_avaudioengine() {   # crashed with a Bluetooth headset
  assert_not_contains "$(code_of __Record.command)" "AVAudioEngine("
  assert_not_contains "$(code_of __Record.command)" "installTap"
}
test_mac_sound_uses_the_real_device_sample_rate() {   # headphones: distorted and choppy
  assert_contains "$(code_of __Record.command)" "audioProp(agg, kAudioDevicePropertyNominalSampleRate, &rate)"
}
test_recorder_never_makes_sound_or_notifications() {   # disturbs meetings
  local code word; code="$(code_of __Record.command)"
  for word in NSSound NSBeep UNUserNotification NSUserNotification "display notification" afplay "say " AudioServicesPlay; do
    assert_not_contains "$code" "$word"
  done
}
test_recorder_picks_builtin_microphone_by_transport_type() {   # the headset delivered silence
  assert_contains "$(code_of __Record.command)" "transportType == 0x626C746E"
}
test_recorder_prevents_idle_sleep_and_keeps_consent_reminder() {
  assert_contains "$(code_of __Record.command)" "kIOPMAssertionTypePreventUserIdleSystemSleep"
  assert_contains "$(code_of __Record.command)" "Tell the other participants that you are recording."
}
test_no_applescript_with_spliced_dialog_text() {   # quotes broke the dialog
  local line
  line="$(grep -nE 'display dialog \\"(Recording saved|Done!.*basename)' "$REPO/__Record.command" "$REPO/__Transcribe.command")"
  assert_eq "$line" "" "variable text spliced into AppleScript (use on run argv)"
}
test_everything_in_the_repository_is_english() {
  # code, comments, documentation and file names; this file is skipped (it holds the word list)
  local words='nicht|und|oder|der|das|ist|kein|keine|mit|ein|eine|nur|auch|wird|werden|wenn|dann|damit|zum|zur|vom|bei|nach|noch|schon|wir|du|dein|Fehler|Datei|Aufnahme|Aufnahmen|Aufnehmen|aufnehmen|Ordner|Modell|Modelle|Skript|Mikrofon|mikro|Transkribieren|transkribieren|transkribiere|Installieren|Rohdaten'
  local found
  found="$(cd "$REPO" && { git ls-files -co --exclude-standard | grep -v '^\.idea/'; } | while IFS= read -r f; do
    [[ -f "$f" && "$f" != tests/static_test.sh ]] || continue
    printf '%s\n' "$f" | LC_ALL=en_US.UTF-8 grep -E "(^|[^A-Za-z])($words)([^A-Za-z]|$)" | sed 's/^/file name: /'
    LC_ALL=en_US.UTF-8 grep -InE "[äöüÄÖÜß]|(^|[^A-Za-z])($words)([^A-Za-z]|$)" "$f" | sed "s|^|$f:|"
  done)"
  assert_eq "$found" "" "German text left"
}
test_recordings_transcripts_and_models_are_ignored_by_git() {
  local f; for f in a.m4a a.aac a.mp3 a.wav a.mp4 a.mov a.txt ggml-x.bin; do
    git -C "$REPO" check-ignore -q "$f" || fail "$f would end up in the repository"
  done
}
test_readme_shows_the_guide_pictures_in_setup_order() {
  local shown expected f
  shown="$(grep -oE '\]\(docs/guide/[^)]+\.gif\)' "$REPO/README.md" | sed 's/^](//; s/)$//')"
  expected="$(printf 'docs/guide/%s.gif\n' 1-install 2-models 3-create-app 4-record 5-transcribe)"
  assert_eq "$shown" "$expected" "pictures in README"
  for f in $expected; do [[ -s "$REPO/$f" ]] || fail "$f is missing"; done
}
