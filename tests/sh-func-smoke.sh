#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET="$ROOT/sshca.sh"

if [ ! -f "$TARGET" ]; then
  echo "MISSING_TARGET: $TARGET" >&2
  exit 1
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sshca-func-XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 预置无口令测试 CA 与用户密钥
ssh-keygen -t ed25519 -f "$tmp/ca_key" -N '' -C test-ca -q >/dev/null 2>&1 || { echo "CA_CREATE_FAILED" >&2; exit 1; }
ssh-keygen -t ed25519 -f "$tmp/id_test" -N '' -C test-user -q >/dev/null 2>&1 || { echo "USER_KEY_CREATE_FAILED" >&2; exit 1; }

# 2=签发(root,ubuntu) 3=查看 4=吊销 3=查看 6=退出
printf '2\n%s\nroot,ubuntu\n\n3\n4\n%s\n3\n6\n' "$tmp/id_test.pub" "$tmp/id_test.pub" \
  | bash "$TARGET" --workspace "$tmp" >"$tmp/out.txt" 2>&1
rc=$?

if [ "$rc" -ne 0 ]; then
  echo "FUNC_SMOKE_EXIT_CODE_$rc" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

if [ ! -f "$tmp/id_test-cert.pub" ]; then
  echo "CERT_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

# CSV 必须把该行标记为 Revoked（吊销后）
if ! grep -F -q ',Revoked' "$tmp/issued_certs.csv"; then
  echo "CSV_REVOKED_MISSING" >&2
  cat "$tmp/issued_certs.csv" >&2
  exit 1
fi

# 记录的 PublicKeyPath 必须仍可被精确匹配（多 principal 含逗号时列不能错位）
awk -v target="$tmp/id_test.pub" '
function csv_split(line, fields,    i,c,field,in_q,n) {
  delete fields; n=0; field=""; in_q=0
  for (i=1; i<=length(line); i++) {
    c=substr(line,i,1)
    if (in_q) {
      if (c=="\"") { if (i<length(line) && substr(line,i+1,1)=="\"") { field=field "\""; i++ } else { in_q=0 } }
      else { field=field c }
    } else {
      if (c=="\"") { in_q=1 }
      else if (c==",") { n++; fields[n]=field; field="" }
      else { field=field c }
    }
  }
  n++; fields[n]=field; return n
}
NR==1{next} NF==0{next}
{ csv_split($0,f); if (f[3]==target && f[6]=="Revoked" && f[2]=="root,ubuntu") found=1 }
END{ exit(found?0:1) }
' "$tmp/issued_certs.csv" || { echo "CSV_ROW_MISMATCH" >&2; cat "$tmp/issued_certs.csv" >&2; exit 1; }

# list_certs 输出应显示完整 principals（含逗号）
if ! grep -F -q 'root,ubuntu' "$tmp/out.txt"; then
  echo "LIST_PRINCIPALS_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

# 吊销后再次查看仍显示 Revoked
if ! grep -F -q 'Revoked' "$tmp/out.txt"; then
  echo "LIST_REVOKED_MISSING" >&2
  cat "$tmp/out.txt" >&2
  exit 1
fi

echo FUNC_SMOKE_OK
