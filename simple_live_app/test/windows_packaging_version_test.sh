#!/usr/bin/env bash
set -euo pipefail
helper="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../windows/packaging" && pwd)/windows_version.sh"
passed=0
while IFS='|' read -r input expected; do
  actual=$(bash "$helper" "$input")
  if [[ $actual != "$expected" ]]; then
    echo "FAIL: $input -> $actual, expected $expected" >&2
    exit 1
  fi
  passed=$((passed + 1))
done <<'CASES'
1.12.3+13124|1.12.3.13124
1.12.3+13123|1.12.3.13123
1.2.3|1.2.3.0
0.0.0+0|0.0.0.0
65535.65535.65535+65535|65535.65535.65535.65535
01.002.0003+00004|1.2.3.4
CASES
for input in '' '1.12' '1.12.3.13124' '1.12.3+abc' '1.12.3-beta+13124' '1.12.3+65536' '65536.1.2+3' '1.2.3+99999999999999999999' '1.2.3+-1' '1.2.3+4 extra'; do
  if bash "$helper" "$input" >/dev/null 2>&1; then
    echo "FAIL: accepted invalid version $input" >&2
    exit 1
  fi
  passed=$((passed + 1))
done
printf '%s version cases passed\n' "$passed"
