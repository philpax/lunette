#!/usr/bin/env bash
# Dates every tracked file from the commit that last changed it, and every
# submodule file from its submodule's commit.
#
# Cargo and CMake compare mtimes, and a checkout's are newer than the cached
# artifacts. git-restore-mtime stamps nothing on git 2.50 and later. A file
# takes the time its change reached the first-parent history, so a merged
# branch's older commits cannot date it before a cached build. The history
# must be fetched in full.
set -euo pipefail

git -c core.quotePath=false log --first-parent --diff-merges=first-parent --pretty=format:@%ct --name-only |
  awk '/^@/ { stamp = substr($0, 2); next }
       NF && !seen[$0]++ { print stamp "\t" $0 }' |
  while IFS=$'\t' read -r stamp path; do
    if [ -e "$path" ]; then touch -h -d "@$stamp" -- "$path"; fi
  done
git submodule foreach --recursive --quiet '
  stamp=$(git show -s --format=%ct HEAD)
  find . -type f -not -path "./.git/*" -exec touch -h -d "@$stamp" {} +
'
