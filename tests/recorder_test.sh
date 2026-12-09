# The embedded Swift program: does it compile, and do the parts work that can be
# checked without a microphone (writing, sample rate, gaps, crash safety, level)?
need_swift() { command -v swiftc >/dev/null || skip "swiftc is missing"; }

# Cut single declarations out of the program
declaration() { awk -v start="^$2" '$0 ~ start {p=1} p {print} p && (/^}/ || (/^func .*}$/)) {p=0}' "$1"; }
build_harness() {
  need_swift
  extract_swift "$SANDBOX/full.swift"
  { echo "import Foundation"; echo "import AVFoundation"
    local d; for d in "protocol TrackLike" "func log" "final class PCMTrack" "func copyBuffer" "func monoBuffer" "func bar"; do
      [[ -n "$(declaration "$SANDBOX/full.swift" "$d")" ]] || fail "'$d' not found"
      declaration "$SANDBOX/full.swift" "$d"
    done
    cat "$REPO/tests/swift/harness.swift"; } > "$SANDBOX/main.swift"
  swiftc -swift-version 5 -suppress-warnings "$SANDBOX/main.swift" -o "$SANDBOX/harness" || fail "test program does not compile"
}

test_embedded_program_compiles() {
  need_swift; extract_swift "$SANDBOX/full.swift"
  swiftc -swift-version 5 -suppress-warnings "$SANDBOX/full.swift" -o "$SANDBOX/recorder" || fail "does not compile"
}
test_headset_sample_rate_is_converted_correctly() {   # 44.1 kHz stereo -> 48 kHz file
  build_harness; "$SANDBOX/harness" tone "$SANDBOX/a.aac" 44100 2 interleaved 2>&1 || fail "Harness"
  between "$(audio_seconds "$SANDBOX/a.aac")" 2.8 3.3 "length"
  between "$(tone_frequency "$SANDBOX/a.aac" 0.5 2)" 990 1010 "pitch (Hz)"
  assert_eq "$(holes "$SANDBOX/a.aac" 0.5 2)" 0 "holes"
}
test_call_mode_sample_rate_16k_works() {
  build_harness; "$SANDBOX/harness" tone "$SANDBOX/a.aac" 16000 1 planar 2>&1 || fail "Harness"
  between "$(tone_frequency "$SANDBOX/a.aac" 0.5 2)" 990 1010 "pitch (Hz)"
}
test_microphone_with_three_channels_is_recorded() {   # the built-in MacBook microphone has 3 channels
  build_harness
  "$SANDBOX/harness" raw "$SANDBOX/a.aac" 48000 3 interleaved 2>&1 || fail "Harness (interleaved)"
  between "$(audio_seconds "$SANDBOX/a.aac")" 2.8 3.3 "length"
  between "$(tone_frequency "$SANDBOX/a.aac" 0.5 2)" 990 1010 "pitch (Hz)"
  "$SANDBOX/harness" raw "$SANDBOX/b.aac" 48000 3 planar 2>&1 || fail "Harness (planar)"
  between "$(tone_frequency "$SANDBOX/b.aac" 0.5 2)" 990 1010 "pitch (Hz), planar"
}
test_interrupted_track_is_padded_with_silence() {
  build_harness; "$SANDBOX/harness" gap "$SANDBOX/a.aac" 48000 1 planar > "$SANDBOX/log" 2>&1 || fail "Harness"
  between "$(audio_seconds "$SANDBOX/a.aac")" 3.7 4.4 "length including the pause"
  assert_contains "$(cat "$SANDBOX/log")" "gap filled with silence"
}
test_file_stays_readable_after_a_crash() {
  build_harness; "$SANDBOX/harness" crash "$SANDBOX/a.aac" 48000 1 planar >/dev/null 2>&1 && fail "harness should crash"
  between "$(audio_seconds "$SANDBOX/a.aac")" 2.5 3.3 "readable length after a crash"
}
test_level_meter_shows_quiet_speech() {
  build_harness
  assert_eq "$("$SANDBOX/harness" bar 0)" "[..........]"
  assert_eq "$("$SANDBOX/harness" bar 0.01)" "[####......]" "quiet speech (-40 dB)"
  assert_eq "$("$SANDBOX/harness" bar 1)" "[##########]"
}
