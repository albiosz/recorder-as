# __App-erstellen.command: baut echte Apps, aber in der Sandbox; sie werden nie gestartet.
build() {   # build ordnername
  PROJECT="$SANDBOX/$1"; mkdir -p "$PROJECT"
  cp "$REPO/__App-erstellen.command" "$REPO/__Aufnehmen.command" "$PROJECT/"
  APP_ORDNER="$SANDBOX/Applications" /bin/bash "$PROJECT/__App-erstellen.command" > "$SANDBOX/out" 2>&1 || fail "$(cat "$SANDBOX/out")"
}
source_of() { /usr/bin/osadecompile "$SANDBOX/Applications/$1.app/Contents/Resources/Scripts/main.scpt"; }

test_builds_both_apps_pointing_to_the_script() {
  build projekt
  local name; for name in Aufnehmen Record; do
    assert_contains "$(source_of $name)" "$PROJECT/__Aufnehmen.command"
  done
}
test_app_opens_only_one_terminal_window() {
  build projekt; local s; s="$(source_of Aufnehmen | tr -d '\t')"
  assert_contains "$s" 'application "Terminal" is running'
  assert_contains "$s" "do script cmd in window 1"
  # "activate" vor dem Prüfen hatte immer ein zusätzliches leeres Fenster erzeugt
  assert_not_contains "$s" $'tell application "Terminal"\nactivate'
}
test_works_with_spaces_and_quotes_in_folder_name() {
  build 'Mein "neues" Projekt'
  assert_contains "$(source_of Aufnehmen)" '\"neues\" Projekt/__Aufnehmen.command'
}
