# Prüfungen am Quelltext: Syntax und bewusste Entscheidungen, die nicht zurückfallen dürfen.
code_of() { grep -vE '^[[:space:]]*(#|//)' "$REPO/$1"; }   # ohne Kommentarzeilen

test_all_scripts_parse_with_bash_3_2() {
  local f; for f in "$REPO"/*.command "$REPO"/tests/*.sh; do /bin/bash -n "$f" || fail "Syntaxfehler: $f"; done
}
test_scripts_are_executable_and_set_path() {
  local f; for f in "$REPO"/__*.command; do
    [[ -x "$f" ]] || fail "nicht ausführbar: $f"
    [[ "$f" == *__App-erstellen.command ]] && continue
    grep -q '^export PATH="/opt/homebrew/bin:/usr/local/bin:' "$f" || fail "Homebrew fehlt im PATH: $f"
  done
}
test_recorder_does_not_use_avaudioengine() {   # Absturz mit Bluetooth-Kopfhörer
  assert_not_contains "$(code_of __Aufnehmen.command)" "AVAudioEngine("
  assert_not_contains "$(code_of __Aufnehmen.command)" "installTap"
}
test_mac_sound_uses_the_real_device_sample_rate() {   # Kopfhörer: verzerrt und löchrig
  assert_contains "$(code_of __Aufnehmen.command)" "audioProp(agg, kAudioDevicePropertyNominalSampleRate, &rate)"
}
test_recorder_never_makes_sound_or_notifications() {   # stört in Meetings
  local code word; code="$(code_of __Aufnehmen.command)"
  for word in NSSound NSBeep UNUserNotification NSUserNotification "display notification" afplay "say " AudioServicesPlay; do
    assert_not_contains "$code" "$word"
  done
}
test_recorder_picks_builtin_microphone_by_transport_type() {   # Headset lieferte Stille
  assert_contains "$(code_of __Aufnehmen.command)" "transportType == 0x626C746E"
}
test_recorder_prevents_idle_sleep_and_keeps_consent_reminder() {
  assert_contains "$(code_of __Aufnehmen.command)" "kIOPMAssertionTypePreventUserIdleSystemSleep"
  assert_contains "$(code_of __Aufnehmen.command)" "Tell the other participants that you are recording."
}
test_no_applescript_with_spliced_dialog_text() {   # Anführungszeichen zerlegten den Dialog
  local line
  line="$(grep -nE 'display dialog \\"(Recording saved|Done!.*basename)' "$REPO/__Aufnehmen.command" "$REPO/__Transkribieren.command")"
  assert_eq "$line" "" "variable text spliced into AppleScript (use on run argv)"
}
test_everything_the_user_sees_is_english() {
  # Kommentare dürfen deutsch bleiben; Datei-/Ordnernamen und Bezeichner sind ausgenommen
  local f found=""
  for f in "$REPO"/__*.command; do
    found="$found$(grep -vE '^[[:space:]]*(#|//)' "$f" \
      | sed -E -e 's@[[:space:]]+(#|//)[[:space:]].*$@@' -e 's/__[A-Za-z-]+\.command//g' \
          -e 's/AUF[A-Z]+_[A-Z_]+//g; s/Aufnahmen//g; s/Aufnehmen//g; s/aufnehmen[-.A-Za-z$]*//g' \
          -e 's@Library/Caches/transkribieren@@g; s/transkribiere\(\)//g; s/if transkribiere "/if "/' \
      | LC_ALL=en_US.UTF-8 grep -E '[äöüÄÖÜß]|(^|[^A-Za-z_])(nicht|und|oder|der|die|das|ist|kein|keine|mit|ein|eine|Fehler|Datei|Aufnahme|Mikrofon|mikro|Modell|Ton|Fertig|Abbrechen|Starten|Sprache|Deutsch|Englisch|Automatisch|Zeitmarken|Behalten|Transkribieren|Neustart|Puffer|Pegel|wird|Std)([^A-Za-z_]|$)' \
      | sed "s|^|${f##*/}: |")"
  done
  assert_eq "$found" "" "German text left in the scripts"
}
test_recordings_transcripts_and_models_are_ignored_by_git() {
  local f; for f in a.m4a a.aac a.mp3 a.wav a.mp4 a.mov a.txt ggml-x.bin; do
    git -C "$REPO" check-ignore -q "$f" || fail "$f würde mit ins Repo kommen"
  done
}
