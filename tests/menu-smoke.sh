#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET="$ROOT/sshca.sh"

if [ ! -f "$TARGET" ]; then
  echo "MISSING_TARGET: $TARGET" >&2
  exit 1
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sshca-menu-XXXXXX")
trap 'rm -rf "$tmp"' EXIT

real="$ROOT/ssh_ca_data"
before=""
if [ -d "$real" ]; then
  before=$(ls -la "$real" 2>&1 || true)
fi

# 9=invalid, 3=view logs(empty), 4=revoke(no CA), 5=deploy(no CA key), 6=exit
printf '9\n3\n4\n5\n6\n' | bash "$TARGET" --workspace "$tmp" >"$tmp/out.txt" 2>&1
rc=$?

after=""
if [ -d "$real" ]; then
  after=$(ls -la "$real" 2>&1 || true)
fi

if [ "$rc" -ne 0 ]; then
  echo "MENU_EXIT_CODE_$rc" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

if [ "$before" != "$after" ]; then
  echo "REAL_SSH_CA_DATA_CHANGED" >&2
  exit 1
fi

if ! grep -E -q "无效|Invalid" "$tmp/out.txt"; then
  echo "ASSERT_INVALID_CHOICE_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

if ! grep -F -q "找不到 CA 私钥" "$tmp/out.txt"; then
  echo "ASSERT_REVOKE_NO_CA_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

if ! grep -F -q "CA 公钥不存在" "$tmp/out.txt"; then
  echo "ASSERT_DEPLOY_NO_CA_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

if ! grep -E -q "退出|Bye|再见" "$tmp/out.txt"; then
  echo "ASSERT_EXIT_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

echo MENU_SMOKE_OK