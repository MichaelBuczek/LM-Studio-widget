#!/usr/bin/env zsh
set -euo pipefail

# Prototype collector check for step 1.
if ! command -v lms >/dev/null 2>&1; then
  echo '{"lmStudioReachable":false,"error":"lms command not found"}'
  exit 0
fi

if ! output="$(lms ps --json 2>/dev/null)"; then
  echo '{"lmStudioReachable":false,"error":"lms ps --json failed"}'
  exit 0
fi

if [[ -z "$output" ]]; then
  echo '{"lmStudioReachable":false,"error":"empty output"}'
  exit 0
fi

echo "$output"
