# __Installieren.command mit nachgemachtem Homebrew.
prepare() {
  install_script __Installieren.command "${1:-/usr/bin:/bin}"
  stub curl <<'STUB'
#!/bin/bash
echo "$*" >> "$CALLS/curl"
STUB
}
make_brew() { stub brew <<'STUB'
#!/bin/bash
echo "$*" >> "$CALLS/brew"; exit ${STUB_BREW_RC:-0}
STUB
}
run_app() { local rc; /bin/bash "$APP/__Installieren.command" > "$SANDBOX/out" 2>&1; rc=$?; OUT="$(cat "$SANDBOX/out")"; return $rc; }

test_installs_tools_and_warns_that_model_is_missing() {
  prepare; make_brew; run_app
  assert_eq "$(cat "$CALLS/brew")" "install ffmpeg whisper-cpp"
  assert_contains "$OUT" "Das Modell fehlt noch"
  assert_contains "$OUT" "$HOME/whisper/ggml-large-v3.bin"
  assert_no_file "$CALLS/curl"   # das Modell wird bewusst nicht geladen
}
test_reports_when_model_is_present() {
  prepare; make_brew; mkdir -p "$HOME/whisper"; : > "$HOME/whisper/ggml-large-v3.bin"; run_app
  assert_contains "$OUT" "Modell gefunden"; assert_not_contains "$OUT" "Das Modell fehlt noch"
}
test_missing_homebrew_is_explained_not_installed() {
  prepare; run_app && fail "sollte fehlschlagen"
  assert_contains "$(cat "$SANDBOX/out")" "Homebrew ist nicht installiert"
  assert_no_file "$CALLS/curl"
}
test_failed_installation_is_reported() {
  prepare; make_brew; export STUB_BREW_RC=1; run_app && fail "sollte fehlschlagen"
  assert_contains "$(cat "$SANDBOX/out")" "fehlgeschlagen"
}
