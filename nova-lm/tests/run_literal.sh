#!/bin/bash
# Usage: bash nova-lm/tests/run_literal.sh — literal runs laid over a sentence (nova_literal.h), no model needed.
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CXX:-c++}" -O2 -std=c++17 -Werror -Wall -I.. test_literal.cc -o "$out/test_literal"
"$out/test_literal"
