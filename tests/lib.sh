# Shared helpers. Runs with /bin/bash 3.2.
# Ground rule: tests NEVER touch real user data (HOME is redirected) and show
# no windows (osascript, open and the Trash are fakes).
REPO="${REPO:-$(cd .. && pwd)}"

setup_sandbox() {
  SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/tr-test.XXXXXX")" || exit 1
  REAL_HOME="$HOME"
  export SANDBOX REAL_HOME HOME="$SANDBOX/home" STUBS="$SANDBOX/stubs" APP="$SANDBOX/app" CALLS="$SANDBOX/calls"
  export TERM=dumb
  mkdir -p "$HOME" "$STUBS" "$APP" "$CALLS" "$SANDBOX/trash"
  make_default_stubs
}
cleanup_sandbox() { [[ "$SANDBOX" == */tr-test.* ]] && rm -rf "$SANDBOX"; }

fail() { echo "FAILED: $*"; exit 1; }
skip() { echo "$*"; exit 77; }
assert_eq() { [[ "$1" == "$2" ]] || fail "${3:-values differ}: expected '$2', got '$1'"; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "'$2' is missing in: $1"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "'$2' should not appear in: $1"; }
assert_file() { [[ -f "$1" ]] || fail "File is missing: $1"; }
assert_no_file() { [[ ! -e "$1" ]] || fail "Should not exist: $1"; }
wait_for_file() { local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [[ -e "$1" ]] && return 0; sleep 0.1; done; return 1; }

stub() { cat > "$STUBS/$1"; chmod +x "$STUBS/$1"; }

make_default_stubs() {
  # osascript: answers dialogs from STUB_* variables. Scripts are checked with
  # osacompile first, so that syntax errors (e.g. caused by quotes) show up.
  stub osascript <<'STUB'
#!/bin/bash
all="$*"
# pure JSON parsing (no user interface) may use the real osascript
[[ "$all" == *NSFileHandle* ]] && exec /usr/bin/osascript "$@"
if [[ "$all" == *"to close (every window"* ]]; then touch "$CALLS/window_closed"; exit 0; fi
script=""; args=(); lang=AppleScript
while [[ $# -gt 0 ]]; do
  case "$1" in
    -e) script="$script$2"$'\n'; shift ;;
    -l) lang="$2"; shift ;;
    -) script="$(cat)" ;;
    *) args+=("$1") ;;
  esac
  shift
done
printf '%s\n' "$script" > "$CALLS/last_script"
printf '%s\n' "$script" >> "$CALLS/all_scripts"
if ! /usr/bin/osacompile -l "$lang" -o "$CALLS/compiled.scpt" "$CALLS/last_script" 2>>"$CALLS/script_errors"; then exit 1; fi
case "$script" in
  *"choose file"*)
    printf '%s\n' "${args[@]}" > "$CALLS/file_dialog_args"
    [[ -n "$STUB_FILE" ]] || exit 1; echo "$STUB_FILE" ;;
  *NSAlert*)
    printf '%s\n' "${args[@]}" > "$CALLS/settings_args"
    printf '%b\n' "$STUB_SETTINGS" ;;
  *"choose from list"*) echo "${STUB_PICK:-false}" ;;
  *"Recording saved"*)
    printf '%s\n' "${args[@]}" > "$CALLS/done_args"
    echo "button returned:${STUB_DONE:-Keep}" ;;
  *'"Download '*) echo "button returned:${STUB_DOWNLOAD:-Download}" ;;
  *"as the default"*) echo "button returned:${STUB_DEFAULT:-Set as default}" ;;
  *"did not work"*|*"failed"*) touch "$CALLS/error_dialog" ;;
  *) printf '%s\n' "${args[@]}" > "$CALLS/info_args"; echo "button returned:OK" ;;
esac
exit 0
STUB
  stub open <<'STUB'
#!/bin/bash
echo "$*" >> "$CALLS/open"
STUB
  stub trash <<'STUB'
#!/bin/bash
mv "$1" "$SANDBOX/trash/"
STUB
}

# Copy of a script into the sandbox. ONLY the copy gets the fakes in front of its
# PATH and /usr/bin/trash replaced. Aborts if that does not work.
install_script() {
  local name="$1" path_dirs="${2:-/opt/homebrew/bin:/usr/local/bin:\$PATH}"
  sed -e "s|^export PATH=.*|export PATH=\"$STUBS:$path_dirs\"|" -e "s|/usr/bin/trash|$STUBS/trash|g" \
    "$REPO/$name" > "$APP/$name"
  grep -q "^export PATH=\"$STUBS:" "$APP/$name" || fail "$name has no 'export PATH' line; the test would not be isolated"
  chmod +x "$APP/$name"
}

# Load one shell function from a script (without running the script)
load_function() {
  eval "$(awk -v start="$2() " 'index($0, start) == 1 {p=1; one = ($0 ~ /}[[:space:]]*(#.*)?$/ && $0 ~ /{.*;.*}/)} p {print} p && (one || /^}/) {p=0}' "$REPO/$1")"
  type "$2" >/dev/null 2>&1 || fail "Function $2 not found in $1"
}

make_tone() {  # make_tone file seconds [frequency]
  PATH="/opt/homebrew/bin:$PATH" ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=${3:-440}:duration=$2" "$1" || fail "ffmpeg cannot create $1"
}
audio_seconds() { PATH="/opt/homebrew/bin:$PATH" ffmpeg -hide_banner -i "$1" -f null - 2>&1 | tr '\r' '\n' | sed -n 's/.*time=\([0-9:.]*\).*/\1/p' | tail -n 1 | awk -F: '{printf "%.2f", $1*3600+$2*60+$3}'; }
between() { awk -v v="$1" -v a="$2" -v b="$3" 'BEGIN{exit !(v>=a && v<=b)}' || fail "${4:-value} = $1, expected between $2 and $3"; }
# Frequency of a sine tone from its zero crossings (section: from second $2, $3 seconds)
tone_frequency() {
  PATH="/opt/homebrew/bin:$PATH" ffmpeg -hide_banner -ss "$2" -t "$3" -i "$1" -af "aformat=channel_layouts=mono:sample_rates=48000,astats" -f null - 2>&1 \
    | sed -n 's/.*Zero crossings rate: *//p' | tail -n 1 | awk '{printf "%.0f", $1*48000/2}'
}
holes() {  # number of silent holes > 50 ms in the section
  PATH="/opt/homebrew/bin:$PATH" ffmpeg -hide_banner -ss "$2" -t "$3" -i "$1" -af "silencedetect=noise=-60dB:d=0.05" -f null - 2>&1 | grep -c "silence_start"
}
# The embedded Swift program as a file
extract_swift() { ( eval "$(sed -n "/^read -r -d '' SWIFT_SRC/,/^SWIFT\$/p" "$REPO/__Record.command")"; printf '%s\n' "$SWIFT_SRC" ) > "$1"; [[ -s "$1" ]] || fail "Swift source not found"; }
recorder_hash() { ( eval "$(sed -n "/^read -r -d '' SWIFT_SRC/,/^SWIFT\$/p" "$REPO/__Record.command")"; printf '%s' "$SWIFT_SRC" | shasum | cut -c1-12 ); }
