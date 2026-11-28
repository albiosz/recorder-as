# __Modelle.command mit nachgemachtem Internet (curl).
prepare() {
  install_script __Modelle.command
  export STUB_PICK="ggml-small.bin  ·  1 MB  ·  Beschreibung  ·  2026-01-01"
  export STUB_SERVE_BYTES=1000
  stub curl <<'STUB'
#!/bin/bash
out=""; url=""
while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift ;; -C) shift ;; http*) url="$1" ;; esac; shift; done
if [[ "$url" == */api/* ]]; then
  echo '[{"path":"README.md","size":1,"lastCommit":{"date":"2026-05-01T00:00:00Z"}},
         {"path":"ggml-small.bin","size":1000,"lastCommit":{"date":"2026-01-01T00:00:00Z"}}]'
else
  echo "$url" >> "$CALLS/downloads"; head -c "$STUB_SERVE_BYTES" /dev/zero > "$out"
fi
STUB
}
run_app() { mkdir -p "$SANDBOX/cwd"; ( cd "$SANDBOX/cwd" && /bin/bash "$APP/__Modelle.command" ) > "$SANDBOX/out" 2>&1; }

test_download_works_on_a_mac_without_model_folder() {
  prepare; run_app || fail "$(cat "$SANDBOX/out")"
  assert_file "$HOME/whisper/ggml-small.bin"
  assert_eq "$(ls -A "$SANDBOX/cwd")" "" "Skript legt Müll im aktuellen Ordner an"
}
test_download_can_be_set_as_default() {
  prepare; mkdir -p "$HOME/whisper"; run_app || fail "$(cat "$SANDBOX/out")"
  assert_eq "$(cat "$HOME/whisper/default-model")" "ggml-small.bin"
  assert_contains "$(cat "$CALLS/downloads")" "/resolve/main/ggml-small.bin"
  assert_no_file "$HOME/whisper/ggml-small.bin.part"
}
test_default_stays_when_declined() {
  prepare; mkdir -p "$HOME/whisper"; export STUB_DEFAULT=Nein; run_app || fail "$(cat "$SANDBOX/out")"
  assert_file "$HOME/whisper/ggml-small.bin"; assert_no_file "$HOME/whisper/default-model"
}
test_wrong_size_is_not_installed() {
  prepare; mkdir -p "$HOME/whisper"; export STUB_SERVE_BYTES=10
  run_app && fail "sollte fehlschlagen"
  assert_no_file "$HOME/whisper/ggml-small.bin"; assert_file "$HOME/whisper/ggml-small.bin.part"
}
test_installed_model_is_not_downloaded_again() {
  prepare; mkdir -p "$HOME/whisper"; : > "$HOME/whisper/ggml-small.bin"; run_app || fail "$(cat "$SANDBOX/out")"
  assert_no_file "$CALLS/downloads"
}
test_model_descriptions() {
  load_function __Modelle.command describe
  assert_contains "$(describe ggml-large-v3-turbo.bin)" "beste Balance"
  assert_contains "$(describe ggml-small.en-q5_1.bin)" "nur Englisch"
  assert_contains "$(describe ggml-small.en-q5_1.bin)" "komprimiert"
  assert_contains "$(describe ggml-brandneu.bin)" "neues Modell"
}
