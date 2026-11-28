# Das eingebettete Swift-Programm: kompiliert es, und stimmen die Teile, die ohne
# Mikrofon prüfbar sind (Schreiben, Abtastrate, Lücken, Absturzsicherheit, Pegel)?
need_swift() { command -v swiftc >/dev/null || skip "swiftc fehlt"; }

# Einzelne Deklarationen aus dem Programm ausschneiden
declaration() { awk -v start="^$2" '$0 ~ start {p=1} p {print} p && (/^}/ || (/^func .*}$/)) {p=0}' "$1"; }
build_harness() {
  need_swift
  extract_swift "$SANDBOX/full.swift"
  { echo "import Foundation"; echo "import AVFoundation"
    local d; for d in "protocol TrackLike" "func log" "final class PCMTrack" "func copyBuffer" "func bar"; do
      [[ -n "$(declaration "$SANDBOX/full.swift" "$d")" ]] || fail "'$d' nicht gefunden"
      declaration "$SANDBOX/full.swift" "$d"
    done
    cat "$REPO/tests/swift/harness.swift"; } > "$SANDBOX/main.swift"
  swiftc -swift-version 5 -suppress-warnings "$SANDBOX/main.swift" -o "$SANDBOX/harness" || fail "Test-Programm kompiliert nicht"
}

test_embedded_program_compiles() {
  need_swift; extract_swift "$SANDBOX/full.swift"
  swiftc -swift-version 5 -suppress-warnings "$SANDBOX/full.swift" -o "$SANDBOX/recorder" || fail "kompiliert nicht"
}
test_headset_sample_rate_is_converted_correctly() {   # 44,1 kHz Stereo -> 48-kHz-Datei
  build_harness; "$SANDBOX/harness" tone "$SANDBOX/a.aac" 44100 2 interleaved 2>&1 || fail "Harness"
  between "$(audio_seconds "$SANDBOX/a.aac")" 2.8 3.3 "Länge"
  between "$(tone_frequency "$SANDBOX/a.aac" 0.5 2)" 990 1010 "Tonhöhe (Hz)"
  assert_eq "$(holes "$SANDBOX/a.aac" 0.5 2)" 0 "Löcher"
}
test_call_mode_sample_rate_16k_works() {
  build_harness; "$SANDBOX/harness" tone "$SANDBOX/a.aac" 16000 1 planar 2>&1 || fail "Harness"
  between "$(tone_frequency "$SANDBOX/a.aac" 0.5 2)" 990 1010 "Tonhöhe (Hz)"
}
test_interrupted_track_is_padded_with_silence() {
  build_harness; "$SANDBOX/harness" gap "$SANDBOX/a.aac" 48000 1 planar > "$SANDBOX/log" 2>&1 || fail "Harness"
  between "$(audio_seconds "$SANDBOX/a.aac")" 3.7 4.4 "Länge inklusive Pause"
  assert_contains "$(cat "$SANDBOX/log")" "Lücke mit Stille gefüllt"
}
test_file_stays_readable_after_a_crash() {
  build_harness; "$SANDBOX/harness" crash "$SANDBOX/a.aac" 48000 1 planar >/dev/null 2>&1 && fail "Harness sollte abstürzen"
  between "$(audio_seconds "$SANDBOX/a.aac")" 2.5 3.3 "lesbare Länge nach Absturz"
}
test_level_meter_shows_quiet_speech() {
  build_harness
  assert_eq "$("$SANDBOX/harness" bar 0)" "[..........]"
  assert_eq "$("$SANDBOX/harness" bar 0.01)" "[####......]" "leise Sprache (-40 dB)"
  assert_eq "$("$SANDBOX/harness" bar 1)" "[##########]"
}
