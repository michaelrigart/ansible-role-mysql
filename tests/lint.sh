#!/usr/bin/env bash
# Check syntax and style, and refuse deprecation warnings.
set -euo pipefail
cd "$(dirname "$0")/.."

log=$(mktemp "${TMPDIR:-/tmp}/mysql-role.XXXXXX")
trap 'rm -f "$log"' EXIT

ansible-playbook -i tests/inventory.yml tests/test.yml --syntax-check 2>&1 | tee -a "$log"
ansible-lint --strict --offline 2>&1 | tee -a "$log"

if grep -q 'DEPRECATION WARNING' "$log"; then
  echo 'FAILED: deprecation warnings' >&2
  exit 1
fi
