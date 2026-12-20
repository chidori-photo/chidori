#!/usr/bin/env bash
# Validate a pull request title as a Conventional Commit (AGENTS.md).
# Usage: scripts/check-pr-title.sh "feat: add something"
set -euo pipefail

title="${1:-}"
pattern='^(feat|fix|test|docs|refactor|chore|build|ci|perf|revert)(\([a-z0-9._/-]+\))?!?: .+'

case "$title" in
  *$'\n'*|*$'\r'*)
    printf 'Pull request title must be a single line.\n' >&2
    exit 1
    ;;
esac

if ! printf '%s\n' "$title" | grep -Eq "$pattern"; then
  printf '%s\n' \
    'Pull request title must be a Conventional Commit, for example:' \
    '  feat: add Add root folder use case' \
    '  fix: reject cross-volume media items' \
    '  test: specify catalog schema' \
    '  docs: update roadmap' >&2
  exit 1
fi
