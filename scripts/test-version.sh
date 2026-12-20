#!/usr/bin/env bash
# test-version.sh — печатает версию тестовой сборки с пометкой test и SHA.
# Формат: <версия>-test+<7 hex>[-dirty] либо <версия>-test+nogit.
set -euo pipefail

REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PLIST="$REPO/app/Info.plist"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST" 2>/dev/null || true)"
if [ -z "$version" ]; then
  echo "test-version.sh: в app/Info.plist нет CFBundleShortVersionString" >&2
  exit 1
fi

suffix="test+nogit"
if root="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)"; then
  root_real="$(cd -- "$root" && pwd -P)"
  repo_real="$(cd -- "$REPO" && pwd -P)"
  if [ "$root_real" = "$repo_real" ]; then
    sha="$(git -C "$REPO" rev-parse HEAD | cut -c1-7)"
    suffix="test+$sha"
    if [ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]; then
      suffix="$suffix-dirty"
    fi
  fi
fi

printf '%s-%s\n' "$version" "$suffix"
