#!/bin/bash
# Explicitly run only to create or reuse your public GitHub fork and push this branch.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(git branch --show-current)" = feature/galaxy-health
test -z "$(git status --porcelain)" || { echo 'Commit or stash local changes first.'; exit 1; }
gh auth status --hostname github.com
owner=$(gh api user --jq .login)
test "$owner" != k97
gh repo fork k97/WearBridge --clone=false --remote=false
target="$owner/WearBridge"
test "$(gh api "repos/$target" --jq '.parent.full_name')" = k97/WearBridge || exit 1
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    git fetch --unshallow https://github.com/k97/WearBridge.git
fi
git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push "https://github.com/$target.git" HEAD:refs/heads/feature/galaxy-health
echo "https://github.com/$target/tree/feature/galaxy-health"
