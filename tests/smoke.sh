#!/usr/bin/env bash
# Smoke test: syntax, help, and the selftest against public reference hosts (needs network).
set -euo pipefail
cd "$(dirname "$0")/.."
bash -n pqc-check
grep -q '^pqc-check ' <<<"$(./pqc-check --version)"
grep -q 'pqc-check tls' <<<"$(./pqc-check --help)"
./pqc-check selftest
# An unreachable host must be reported as a failure, never as a verdict
out=$(./pqc-check tls nonexistent.invalid)
grep -q 'FAIL (unreachable)' <<<"$out"
echo "smoke: all passed"
