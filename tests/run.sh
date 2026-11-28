#!/bin/bash
# Regressionstests. Vor jedem Commit ausführen:
#   tests/run.sh            alles ohne Ton, ohne Fenster, ohne echte Nutzerdaten (ca. 2 Minuten)
#   tests/run.sh --live     zusätzlich echte Aufnahmen (spielt Töne ab, nutzt das Mikrofon)
#   tests/run.sh -k NAME    nur Tests, deren Name NAME enthält
cd "$(dirname "$0")" || exit 2
LIVE=0; FILTER=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --live) LIVE=1 ;;
    -k) FILTER="$2"; shift ;;
    *) echo "Unbekannte Option: $1" >&2; exit 2 ;;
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
    # Jeder Test läuft in eigener Shell mit eigener Sandbox (eigenes HOME)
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
echo "$PASS bestanden, $FAIL fehlgeschlagen, $SKIP übersprungen"
(( FAIL )) && { printf '  %s\n' "${FAILED[@]}"; exit 1; }
(( PASS )) || { echo "Kein Test ausgeführt." >&2; exit 1; }
exit 0
