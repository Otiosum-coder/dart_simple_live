#!/usr/bin/env bash
set -euo pipefail

# Windows numeric versions contain four unsigned 16-bit components.
if (( $# > 1 )); then
  echo 'Usage: windows_version.sh [major.minor.patch+build]' >&2
  exit 64
fi
if (( $# == 1 )); then
  raw_version=$1
else
  packaging_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
  raw_version="$(awk '$1 == "version:" { print $2; exit }' "$packaging_dir/../../pubspec.yaml")"
fi
raw_version=${raw_version%$'\r'}
if [[ ! $raw_version =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)(\+([0-9]+))?$ ]]; then
  echo "Invalid Windows package version: $raw_version" >&2
  exit 65
fi
components=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]:-0}")
normalized=()
for component in "${components[@]}"; do
  # Strip leading zeroes before arithmetic to avoid octal and overflow.
  component="${component#"${component%%[!0]*}"}"
  component=${component:-0}
  if (( ${#component} > 5 )) || (( 10#$component > 65535 )); then
    echo 'Windows version components must be between 0 and 65535.' >&2
    exit 65
  fi
  normalized+=("$component")
done
printf '%s.%s.%s.%s\n' "${normalized[@]}"
