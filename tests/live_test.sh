# Echte Aufnahmen (nur mit --live): braucht die Rechte "Systemaudio-Aufnahme" und
# "Mikrofon" für das Programm, das die Tests startet. Spielt leise Testtöne ab.
# Der Abtastraten-Fehler zeigt sich nur, wenn das Ausgabegerät nicht mit 48 kHz läuft
# (z. B. Bluetooth-Kopfhörer) - nach Änderungen an der Aufnahme damit testen.
build_recorder() {
  pgrep -f "Caches/transkribieren/aufnehmen-[0-9a-f]" >/dev/null && skip "Es läuft gerade eine Aufnahme"
  command -v swiftc >/dev/null || skip "swiftc fehlt"
  extract_swift "$SANDBOX/full.swift"
  swiftc -swift-version 5 -O -suppress-warnings "$SANDBOX/full.swift" -o "$SANDBOX/aufnehmen-livetest" || fail "kompiliert nicht"
  make_tone "$SANDBOX/tone.wav" 6 1000
}
record() {   # record signal [Umgebung...]  -> $SANDBOX/mac.aac|m4a, mic.aac|m4a, log
  local sig="$1"; shift
  env "$@" "$SANDBOX/aufnehmen-livetest" "$SANDBOX/mac.aac" "$SANDBOX/mic.aac" >"$SANDBOX/status" 2>"$SANDBOX/log" & local pid=$!
  sleep 2; afplay -v 0.1 "$SANDBOX/tone.wav"; sleep 1
  kill -0 $pid 2>/dev/null || fail "Programm ist abgestürzt: $(tail -n 5 "$SANDBOX/log")"
  kill -$sig $pid; wait $pid
}
check_tone() { between "$(tone_frequency "$1" 3.5 3)" 990 1010 "Tonhöhe (Hz)"; assert_eq "$(holes "$1" 3.5 3)" 0 "Löcher"; }

test_live_records_mac_sound_and_microphone() {
  build_recorder; record INT || fail "$(cat "$SANDBOX/log")"
  assert_contains "$(cat "$SANDBOX/log")" "Capture method: Core Audio"
  assert_contains "$(cat "$SANDBOX/log")" "Recording finished cleanly"
  check_tone "$SANDBOX/mac.aac"
  between "$(audio_seconds "$SANDBOX/mic.aac")" 7 11 "microphone length"
  grep -E "format|Microphone" "$SANDBOX/log"
}
test_live_files_survive_kill_9() {
  build_recorder; record KILL
  check_tone "$SANDBOX/mac.aac"; between "$(audio_seconds "$SANDBOX/mic.aac")" 6 11 "microphone length"
}
test_live_stalled_capture_is_restarted() {
  build_recorder
  env AUFNEHMEN_TEST_RESTART=1 "$SANDBOX/aufnehmen-livetest" "$SANDBOX/mac.aac" "$SANDBOX/mic.aac" >/dev/null 2>"$SANDBOX/log" & local pid=$!
  sleep 18; kill -INT $pid; wait $pid
  assert_contains "$(cat "$SANDBOX/log")" "Mac audio is running again"
  between "$(audio_seconds "$SANDBOX/mac.aac")" 16 20 "Länge nach Neustart"
}
test_live_screencapturekit_fallback() {
  build_recorder; record INT AUFNEHMEN_ENGINE=sck || fail "$(cat "$SANDBOX/log")"
  assert_contains "$(cat "$SANDBOX/log")" "Capture method: ScreenCaptureKit"
  between "$(audio_seconds "$SANDBOX/mac.m4a")" 5 11 "Länge"
}
