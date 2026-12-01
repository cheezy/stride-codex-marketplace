#!/bin/bash
# Exercises the guarded stage-and-scan block(s) in RELEASE.md (D416).
# Usage: bash scripts/test-scan-guard.sh   (from anywhere inside this catalog)
# Works only in a throwaway directory from mktemp: it clones this catalog there,
# plants a fake token in the clone and in a separate scratch repository, runs
# every block under bash and zsh from each location, and deletes it all after.
# Expected: REFUSED from another repository (0 files staged there), from inside
# .git and from outside any repository; no output at a clean catalog root; an
# index hit on leak.txt at the root, in a subdirectory and in a linked worktree.
K=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 1
awk '/CATALOG_ROOT="\$\(git rev-parse/{on=1} on{sub(/^   /,""); print} on&&/^fi$/{on=0; print "#---"}' "$K/RELEASE.md" > blocks.txt
awk 'BEGIN{RS="#---\n"} NF{print > ("block" ++i ".sh")}' blocks.txt
for b in block*.sh; do cmp -s block1.sh "$b" || echo "WARNING: $b differs from block1.sh"; done
echo "blocks found: $(ls block*.sh | wc -l | tr -d ' ')"
TOKEN="ghp_$(printf 'Z%.0s' $(seq 1 24))"
C="$W/dir with spaces/catalog"
git clone -q "$K" "$C"
git init -q other; printf '%s\n' "$TOKEN" > other/leak.txt
mkdir -p norepo
git -C "$C" worktree add -q -b scan-guard-test "$W/linked wt"
SHELLS="bash"; command -v zsh >/dev/null && SHELLS="bash zsh"
run() { for sh in $SHELLS; do out=$(cd "$2" && $sh "$W/block1.sh" 2>&1); echo "[$1/$sh] ${out:-<no output>}" | cut -c1-160; done; }
run other-repo "$W/other"; echo "  files staged in other repo: $(git -C other diff --cached --name-only | wc -l | tr -d ' ')"
run inside-.git "$C/.git"
run no-repo "$W/norepo"
run catalog-root-clean "$C"
printf '%s\n' "$TOKEN" > "$C/plugins/leak.txt"
run catalog-root-token "$C"
run catalog-subdir-token "$C/plugins"
printf '%s\n' "$TOKEN" > "$W/linked wt/leak.txt"
run linked-worktree-token "$W/linked wt"
