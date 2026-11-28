#!/bin/bash
# Regression tests. Run before every commit:
#  tests/run.sh            everything without sound, windows or real user data (about 2 minutes)
#  tests/run.sh --live     additionally real recordings (plays tones, uses the microphone)
#  tests/run.sh -k NAME    only tests whose name contains NAME
cd "$(dirname "$0")" || exit 2
LIVE=0; FILTER=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --live) LIVE=1 ;;
    -k) FILTER="$2"; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
PASS=0; FAIL=0; SKIP=0; FAILED=()
OUTPUT="$(mktemp "${TMPDIR:-/tmp}/tr-test-out.XXXXXX")"
for file in *_test.sh; do
  [[ "$file" == live_test.sh && $LIVE -eq 0 ]] && continue
  echo "== $file"
  for name in $(sed -n 's/^\(test_[A-Za-z0-9_]*\)().*/\1/p' "$file"); do
    [[ -n "$FILTER" && "$name" != *"$FILTER"* ]] && continue
    # Every test runs in its own shell with its own sandbox (own HOME)
    /bin/bash -c 'source ./lib.sh; source "./$1"; setup_sandbox; trap cleanup_sandbox EXIT; "$2"' _ "$file" "$name" >"$OUTPUT" 2>&1 </dev/null
    case $? in
      0)  PASS=$((PASS + 1)); echo "  ok    $name" ;;
      77) SKIP=$((SKIP + 1)); echo "  SKIP  $name: $(tail -n 1 "$OUTPUT")" ;;
      *)  FAIL=$((FAIL + 1)); FAILED+=("$name"); echo "  FAIL  $name"; tail -n 30 "$OUTPUT" | sed 's/^/        /' ;;
    esac
  done
done
rm -f "$OUTPUT"
echo
echo "$PASS passed, $FAIL failed, $SKIP skipped"
(( FAIL )) && { printf '  %s\n' "${FAILED[@]}"; exit 1; }
(( PASS )) || { echo "No test was run." >&2; exit 1; }
exit 0
