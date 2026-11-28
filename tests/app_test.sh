# __Create-App.command: builds a real app, but inside the sandbox; it is never launched.
build() {   # build folder-name
  PROJECT="$SANDBOX/$1"; mkdir -p "$PROJECT"
  cp "$REPO/__Create-App.command" "$REPO/__Record.command" "$PROJECT/"
  APPS_DIR="$SANDBOX/Applications" /bin/bash "$PROJECT/__Create-App.command" > "$SANDBOX/out" 2>&1 || fail "$(cat "$SANDBOX/out")"
}
source_of_app() { /usr/bin/osadecompile "$SANDBOX/Applications/RecorderAS.app/Contents/Resources/Scripts/main.scpt"; }

test_builds_one_app_called_recorderas_pointing_to_the_script() {
  build project
  assert_eq "$(ls "$SANDBOX/Applications")" "RecorderAS.app"
  assert_contains "$(source_of_app)" "$PROJECT/__Record.command"
}
test_app_opens_only_one_terminal_window() {
  build project; local s; s="$(source_of_app | tr -d '\t')"
  assert_contains "$s" 'application "Terminal" is running'
  assert_contains "$s" "do script cmd in window 1"
  # "activate" before the check always created an extra empty window
  assert_not_contains "$s" $'tell application "Terminal"\nactivate'
}
test_works_with_spaces_and_quotes_in_folder_name() {
  build 'My "new" project'
  assert_contains "$(source_of_app)" '\"new\" project/__Record.command'
}
