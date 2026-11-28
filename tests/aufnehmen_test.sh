# Ablauf von __Aufnehmen.command mit nachgemachtem Aufnahme-Programm (kein Mikrofon,
# kein Ton): Mischen, Warnungen, Rohdaten, Dialog-Knöpfe.
prepare() {   # prepare szenario
  export FAKE="$1"
  install_script __Aufnehmen.command
  cat > "$APP/__Transkribieren.command" <<'STUB'
#!/bin/bash
echo "$1" > "$CALLS/transcribe"
STUB
  chmod +x "$APP/__Transkribieren.command"
  command -v swiftc >/dev/null || skip "swiftc fehlt"
  # Liegt das Programm mit passendem Hash schon da, wird nicht kompiliert
  local cache="$HOME/Library/Caches/transkribieren"; mkdir -p "$cache"
  cat > "$cache/aufnehmen-$(recorder_hash)" <<'FAKEREC'
#!/bin/bash
tone() { ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=440:duration=3" -c:a aac "$1"; }
quiet() { ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=48000:cl=mono" -t 3 -c:a aac "$1"; }
echo "Mikrofon-Berechtigung: erlaubt" >&2
case "$FAKE" in
  nostart)    echo "Konnte die Aufnahme nicht starten" >&2; exit 1 ;;
  ok|crash)   tone "$1"; tone "$2" ;;
  mac_silent) quiet "$1"; tone "$2" ;;
  no_mic)     tone "$1" ;;
  broken_mic) tone "$1"; echo "kaputt" > "$2" ;;
  nothing)    ;;
esac
sleep 3
[[ "$FAKE" == crash ]] && exit 134
echo "Aufnahme sauber beendet" >&2
FAKEREC
  chmod +x "$cache/aufnehmen-$(recorder_hash)"
  OUT_DIR="$HOME/Aufnahmen"
}
run_app() { /bin/bash "$APP/__Aufnehmen.command" > "$SANDBOX/out" 2>&1; RC=$?; OUT="$(cat "$SANDBOX/out")"; }
recording() { ls "$OUT_DIR"/Meeting_*.m4a 2>/dev/null | head -n 1; }
raw_folders() { ls -d "$OUT_DIR"/Rohdaten_* 2>/dev/null; }
dialog_line() { sed -n "$1p" "$CALLS/done_args"; }
dialog_text() { cat "$CALLS/done_args"; }

test_saves_one_mixed_recording_and_cleans_up() {
  prepare ok; run_app; assert_eq "$RC" 0 "$OUT"
  assert_file "$(recording)"; between "$(audio_seconds "$(recording)")" 2.8 3.3 "Länge"
  assert_eq "$(raw_folders)" "" "Rohdaten sollten weg sein"
  assert_file "$HOME/Library/Caches/transkribieren/letzte-aufnahme.log"
  assert_eq "$(dialog_line 1)" "$(basename "$(recording)")"
  assert_contains "$(dialog_line 2)" "Länge der Datei"
  assert_eq "$(dialog_line 3)" "" "keine Warnung erwartet"
  assert_eq "$(dialog_line 4)" 1 "Transkribieren anbieten"
  wait_for_file "$CALLS/window_closed" || fail "Fenster wird nicht geschlossen"
}
test_silent_mac_warns_and_the_dialog_still_appears() {   # Warnung enthält Anführungszeichen
  prepare mac_silent; run_app; assert_eq "$RC" 0 "$OUT"
  assert_file "$CALLS/done_args"
  assert_contains "$(dialog_text)" "Der Mac-Ton war komplett stumm"
  assert_contains "$(dialog_text)" '"Systemaudio-Aufnahme"'
  sleep 0.3; assert_no_file "$CALLS/window_closed"
}
test_missing_microphone_still_saves_and_warns() {
  prepare no_mic; run_app; assert_file "$(recording)"
  assert_contains "$(dialog_text)" "kein Mikrofon"
}
test_unreadable_track_does_not_lose_the_other_one() {
  prepare broken_mic; run_app; assert_file "$(recording)"
  assert_contains "$(dialog_text)" "kein Mikrofon"
}
test_crash_keeps_raw_files_and_says_so() {
  prepare crash; run_app; assert_file "$(recording)"
  local raw; raw="$(raw_folders)"; [[ -n "$raw" ]] || fail "Rohdaten wurden gelöscht"
  assert_file "$raw/mac.aac"; assert_file "$raw/mikro.aac"
  assert_contains "$(dialog_text)" "abgestürzt"; assert_contains "$(dialog_text)" "$raw"
}
test_start_failure_reports_error() {
  prepare nostart; run_app; assert_eq "$RC" 1
  assert_contains "$OUT" "Die Aufnahme konnte nicht starten"; assert_file "$CALLS/error_dialog"
  assert_contains "$(cat "$HOME/Library/Caches/transkribieren/letzte-aufnahme.log")" "Konnte die Aufnahme nicht starten"
}
test_nothing_recorded_is_an_error() {
  prepare nothing; run_app; assert_eq "$RC" 1; assert_contains "$OUT" "Es wurde kein Ton aufgenommen"
}
test_keep_button_keeps_the_file() {
  prepare ok; export STUB_DONE=Behalten; run_app; assert_file "$(recording)"; assert_no_file "$CALLS/transcribe"
}
test_delete_button_moves_recording_to_trash() {
  prepare ok; export STUB_DONE="Löschen"; run_app; assert_eq "$RC" 0 "$OUT"
  assert_eq "$(recording)" "" "Datei noch da"
  assert_eq "$(ls "$SANDBOX/trash" | grep -c '^Meeting_.*m4a$')" 1 "nicht im Papierkorb"
  wait_for_file "$CALLS/window_closed" || fail "Fenster wird nicht geschlossen"
}
test_delete_after_crash_also_trashes_raw_files() {
  prepare crash; export STUB_DONE="Löschen"; run_app
  assert_eq "$(recording)$(raw_folders)" ""
  assert_eq "$(ls "$SANDBOX/trash" | wc -l | tr -d ' ')" 2
}
test_transcribe_button_hands_over_the_recording() {
  prepare ok; export STUB_DONE=Transkribieren; run_app
  assert_eq "$(cat "$CALLS/transcribe")" "$(recording)"
}
test_existing_recordings_are_never_overwritten() {
  prepare ok; mkdir -p "$OUT_DIR"
  local m; for m in 0 1; do echo alt > "$OUT_DIR/Meeting_$(date -v+${m}M +%Y-%m-%d_%H-%M).m4a"; done
  run_app
  assert_eq "$(cat "$OUT_DIR"/Meeting_*[0-9][0-9]-[0-9][0-9].m4a | sort -u)" "alt"
  assert_eq "$(ls "$OUT_DIR"/Meeting_*_2.m4a | wc -l | tr -d ' ')" 1
}
test_custom_output_folder() {
  prepare ok; export AUFNAHMEN_ORDNER="$SANDBOX/Mein Ordner"; OUT_DIR="$AUFNAHMEN_ORDNER"; run_app; assert_file "$(recording)"
}
