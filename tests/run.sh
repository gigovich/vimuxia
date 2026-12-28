#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
for test in tests/*.lua; do
  printf '== %s\n' "$test"
  nvim --clean --headless --cmd 'set rtp+=.' -l "$test"
done
