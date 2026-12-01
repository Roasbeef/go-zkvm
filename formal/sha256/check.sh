#!/usr/bin/env bash
# Check the Lean proofs, and compare their model with this repository's
# guest source. See README.md. Everything it builds is in a temporary
# directory.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# elan reads lean-toolchain from this directory.
lean --version
lean -DwarningAsError=true AccelSha.lean

python3 -I harness.py prepare "$work/harness"
(cd "$work/harness" && GOWORK=off go build -o ../run .)
"$work/run"
"$work/run" staged > "$work/go.txt"

cat AccelSha.lean Staged.lean > "$work/Staged.lean"
lean "$work/Staged.lean" | grep -E '^[0-9]+ \[' > "$work/lean.txt"
if [[ $(wc -l < "$work/go.txt") -ne 160 ]]; then
    echo "the harness printed the wrong number of lengths" >&2
    exit 1
fi
cmp "$work/go.txt" "$work/lean.txt"
echo "ok: Lean and Go stage the same bytes for 160 lengths"

python3 -I harness.py mutate "$work/harness" "$work/mutant"
