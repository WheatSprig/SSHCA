#!/usr/bin/env bash
# sshca.sh - SSH CA 管理工具 (Bash)
# 与 sshca.ps1 功能对齐：建 CA / 签发 / 查看 / 吊销 / 部署
set -u

WORKSPACE="./ssh_ca_data"

usage() {
  cat <<'EOF'
用法: bash ./sshca.sh [--workspace <path>] [-h|--help]

选项:
  --workspace <path>  指定工作目录（默认: ./ssh_ca_data）
  -h, --help          显示帮助
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --workspace)
      [ $# -ge 2 ] || { echo "❌ 错误: --workspace 需要一个路径参数"; exit 1; }
      WORKSPACE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "❌ 未知参数: $1"
      usage
      exit 1
      ;;
  esac
done

CA_KEY="$WORKSPACE/ca_key"
CA_PUB="$WORKSPACE/ca_key.pub"
KRL_PATH="$WORKSPACE/revoked_keys.krl"
CERTS_LOG="$WORKSPACE/issued_certs.csv"

# --- 工具函数 ---

expand_tilde() {
  local p="$1"
  case "$p" in
    "~/"*) printf '%s/%s' "${HOME:-~}" "${p#~/}" ;;
    "~") printf '%s' "${HOME:-~}" ;;
    *) printf '%s' "$p" ;;
  esac
}

ensure_workspace() {
  if [ ! -d "$WORKSPACE" ]; then
    echo "📁 首次运行，正在创建工作目录: $WORKSPACE"
    mkdir -p "$WORKSPACE"
  fi
  if [ ! -f "$CERTS_LOG" ]; then
    printf 'ID,Principals,PublicKeyPath,CertPath,Validity,Status\n' > "$CERTS_LOG"
  fi
}

csv_escape() {
  # 简单 CSV 转义：若包含逗号/引号/换行则加双引号
  local s="$1"
  case "$s" in
    *,*|*\"*|*$'\n'*|*$'\r'*)
      s=${s//\"/\"\"}
      printf '"%s"' "$s"
      ;;
    *)
      printf '%s' "$s"
      ;;
  esac
}

csv_append() {
  local id principals pub cert validity status
  id=$(csv_escape "$1")
  principals=$(csv_escape "$2")
  pub=$(csv_escape "$3")
  cert=$(csv_escape "$4")
  validity=$(csv_escape "$5")
  status=$(csv_escape "$6")
  printf '%s,%s,%s,%s,%s,%s\n' "$id" "$principals" "$pub" "$cert" "$validity" "$status" >> "$CERTS_LOG"
}

# 共享 CSV 解析器（awk 状态机，正确处理引号字段与 "" 转义）
CSV_AWK_PARSER='
function csv_split(line, fields,    i,c,field,in_q,n) {
  delete fields
  n=0; field=""; in_q=0
  for (i=1; i<=length(line); i++) {
    c=substr(line,i,1)
    if (in_q) {
      if (c=="\"") {
        if (i<length(line) && substr(line,i+1,1)=="\"") { field=field "\""; i++ }
        else { in_q=0 }
      } else {
        field=field c
      }
    } else {
      if (c=="\"") { in_q=1 }
      else if (c==",") { n++; fields[n]=field; field="" }
      else { field=field c }
    }
  }
  n++; fields[n]=field
  return n
}
function csv_escape_field(s,    t) {
  t=s
  if (index(t,",")>0 || index(t,"\"")>0 || index(t,"\n")>0 || index(t,"\r")>0) {
    gsub(/"/,"\"\"",t)
    return "\"" t "\""
  }
  return t
}
'

# --- 功能 ---

show_menu() {
  echo ""
  echo "===================== SSH CA 管理工具 (Bash) ====================="
  echo " 1. 创建新的 CA (证书颁发机构)"
  echo " 2. 签发短期用户证书 (并尝试加载 Agent)"
  echo " 3. 查看已签发的证书记录"
  echo " 4. 吊销用户公钥 (更新 KRL 列表)"
  echo " 5. 部署 CA 公钥到目标服务器"
  echo " 6. 退出"
  echo "=================================================================="
}

create_ca() {
  echo ""
  echo "--- 创建新的 CA ---"
  if [ -f "$CA_KEY" ]; then
    echo "⚠️  CA 私钥已存在: $CA_KEY"
    printf "确认要覆盖吗? 这将使之前签发的所有证书失效。(y/n): "
    local confirm
    if ! IFS= read -r confirm; then confirm=""; fi
    case "$confirm" in
      y|Y) ;;
      *)
        echo "❌ 操作已取消。"
        return
        ;;
    esac
  fi

  echo "🔑 请为 CA 根密钥设置一个强密码 (Passphrase):"
  if ssh-keygen -t ed25519 -f "$CA_KEY" -C "ssh-ca-root-$(date +%F)" -q; then
    chmod 600 "$CA_KEY" 2>/dev/null || true
    echo "✅ CA 已成功创建:"
    echo "   私钥: $CA_KEY"
    echo "   公钥: $CA_PUB"
    echo "💡 请务必备份这两个私钥，不要泄露。"
  else
    echo "❌ CA 创建失败。"
  fi
}

issue_cert() {
  echo ""
  echo "--- 签发用户证书 ---"
  if [ ! -f "$CA_KEY" ]; then
    echo "❌ 错误: 找不到 CA 私钥，请先执行选项 '1' 创建 CA。"
    return
  fi

  local default_key="$HOME/.ssh/id_ed25519.pub"
  local key_path
  printf "请输入用户公钥的路径 [默认: %s]: " "$default_key"
  if ! IFS= read -r key_path; then key_path=""; fi
  if [ -z "$key_path" ]; then
    key_path="$default_key"
  fi
  key_path=$(expand_tilde "$key_path")

  if [ ! -f "$key_path" ]; then
    echo "❌ 错误: 文件不存在或不是一个有效的文件路径: $key_path"
    return
  fi

  local principals
  printf "请输入允许登录的用户名 (用英文逗号分隔，例如 root,ubuntu): "
  if ! IFS= read -r principals; then principals=""; fi
  # trim spaces
  principals=$(printf '%s' "$principals" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  if [ -z "$principals" ]; then
    echo "❌ 错误: 用户名不能为空。"
    return
  fi

  local validity
  printf "请输入证书有效期 (兼顾安全) [默认: +8h]: "
  if ! IFS= read -r validity; then validity=""; fi
  if [ -z "$validity" ]; then
    validity="+8h"
  fi

  local key_dir key_file cert_path cert_id
  key_dir=$(dirname "$key_path")
  key_file=$(basename "$key_path")
  cert_path="$key_dir/${key_file%.pub}-cert.pub"
  cert_id="cert-$$-$(date +%Y%m%d%H%M%S)"

  if ssh-keygen -s "$CA_KEY" -I "$cert_id" -n "$principals" -V "$validity" "$key_path"; then
    echo "✅ 证书已成功签发: $cert_path"

    csv_append "$cert_id" "$principals" "$key_path" "$cert_path" "$validity" "Active"

    # 尝试加载到 ssh-agent（失败不致命）
    local private_key_path
    private_key_path="${key_path%.pub}"
    if [ -f "$private_key_path" ]; then
      if command -v ssh-add >/dev/null 2>&1; then
        echo "🔑 正在尝试将私钥加载到 SSH Agent..."
        if ssh-add "$private_key_path" >/dev/null 2>&1; then
          echo "💡 加载完成。"
        else
          echo "⚠️  ssh-add 未能加载私钥（ssh-agent 可能未运行），可稍后手动执行: ssh-add \"$private_key_path\""
        fi
      fi
    fi
  else
    echo "❌ 证书签发失败。"
  fi
}

list_certs() {
  echo ""
  echo "--- 查看已签发的证书记录 ---"
  if [ ! -f "$CERTS_LOG" ]; then
    echo "❌ 找不到证书记录文件: $CERTS_LOG"
    return
  fi

  # CSV 感知表格输出（支持引号字段/逗号 principals），不依赖 column
  awk "$CSV_AWK_PARSER"'
    NR==1 {
      printf "%-28s %-20s %-10s %-8s\n", "ID", "Principals", "Validity", "Status"
      printf "%-28s %-20s %-10s %-8s\n", "----------------------------", "--------------------", "----------", "--------"
      next
    }
    NF==0 { next }
    {
      csv_split($0,f)
      id=f[1]; principals=f[2]; validity=f[5]; status=f[6]
      printf "%-28s %-20s %-10s %-8s\n", id, principals, validity, status
    }
  ' "$CERTS_LOG"

  local count
  count=$(awk 'END{print (NR>0?NR-1:0)}' "$CERTS_LOG")
  echo ""
  echo "共 ${count} 条记录。完整记录见: $CERTS_LOG"
}

revoke_key() {
  echo ""
  echo "--- 吊销用户公钥 ---"
  if [ ! -f "$CA_KEY" ]; then
    echo "❌ 错误: 找不到 CA 私钥，无法执行吊销操作。"
    return
  fi

  local pub_key
  printf "请输入要吊销的“公钥”文件路径: "
  if ! IFS= read -r pub_key; then pub_key=""; fi
  pub_key=$(expand_tilde "$pub_key")

  if [ ! -f "$pub_key" ]; then
    echo "❌ 错误: 文件不存在或不是一个有效的文件路径: $pub_key"
    return
  fi

  local rc=0
  if [ -f "$KRL_PATH" ]; then
    ssh-keygen -u -f "$KRL_PATH" "$pub_key" || rc=$?
  else
    ssh-keygen -k -f "$KRL_PATH" "$pub_key" || rc=$?
  fi

  if [ $rc -eq 0 ]; then
    echo "✅ 公钥已添加到吊销列表: $KRL_PATH"
    echo "💡 请注意：你需要将 KRL 文件部署到服务器并重启 sshd 才能生效。"

    # 更新 CSV 中匹配 PublicKeyPath 的记录为 Revoked（CSV 感知解析）
    if [ -f "$CERTS_LOG" ]; then
      local tmp
      tmp=$(mktemp "${TMPDIR:-/tmp}/sshca-certs.XXXXXX" 2>/dev/null || mktemp 2>/dev/null || printf '%s' "$CERTS_LOG.tmp")
      awk -v target="$pub_key" "$CSV_AWK_PARSER"'
        BEGIN{OFS=","}
        NR==1 { print; next }
        NF==0 { next }
        {
          csv_split($0,f)
          path=f[3]
          if (path == target) { f[6]="Revoked" }
          print csv_escape_field(f[1]), csv_escape_field(f[2]), csv_escape_field(f[3]), csv_escape_field(f[4]), csv_escape_field(f[5]), csv_escape_field(f[6])
        }
      ' "$CERTS_LOG" > "$tmp" && mv "$tmp" "$CERTS_LOG"
    fi
  else
    echo "❌ 吊销失败。"
  fi
}

deploy_ca() {
  echo ""
  echo "--- 部署 CA 公钥到目标服务器 ---"

  if [ ! -f "$CA_PUB" ]; then
    echo "❌ CA 公钥不存在，请先执行选项 '1' 创建 CA。"
    return
  fi

  echo "请选择方式:"
  echo " 1. 自动部署 (通过 scp/ssh 直接配置目标服务器)"
  echo " 2. 手动部署 (生成一段独立命令并输出)"
  printf "请输入 [1-2]: "
  local deploy_choice
  if ! IFS= read -r deploy_choice; then deploy_choice=""; fi

  case "$deploy_choice" in
    1)
      echo "💡 该操作会将公钥文件上传到服务器（不会上传 CA 私钥）。"
      printf "请输入目标服务器地址 (例如 root@192.168.1.100): "
      local server_target
      if ! IFS= read -r server_target; then server_target=""; fi
      server_target=$(printf '%s' "$server_target" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      if [ -z "$server_target" ]; then
        echo "❌ 错误: 服务器地址不能为空。"
        return
      fi

      echo "🚀 正在通过 scp 上传 CA 公钥到临时目录..."
      if ! scp "$CA_PUB" "$server_target:/tmp/ca.pub"; then
        echo "❌ 连接服务器或上传文件失败，请确保您当前有权访问该服务器。"
        return
      fi

      local has_krl="no"
      if [ -f "$KRL_PATH" ]; then
        has_krl="yes"
        echo "吊销列表(KRL): $KRL_PATH"
        echo "🚀 正在上传 KRL 吊销列表到临时目录..."
        if ! scp "$KRL_PATH" "$server_target:/tmp/revoked_keys.krl"; then
          echo "❌ KRL 上传失败。"
          return
        fi
      fi

      local ssh_command
      ssh_command="sudo mv /tmp/ca.pub /etc/ssh/ca.pub
sudo chmod 644 /etc/ssh/ca.pub
sudo chown root:root /etc/ssh/ca.pub
if ! grep -qxF 'TrustedUserCAKeys /etc/ssh/ca.pub' /etc/ssh/sshd_config; then
    echo 'TrustedUserCAKeys /etc/ssh/ca.pub' | sudo tee -a /etc/ssh/sshd_config
fi"

      if [ "$has_krl" = "yes" ]; then
        ssh_command="$ssh_command
sudo mv /tmp/revoked_keys.krl /etc/ssh/revoked_keys.krl
sudo chmod 644 /etc/ssh/revoked_keys.krl
sudo chown root:root /etc/ssh/revoked_keys.krl
if ! grep -qxF 'RevokedKeys /etc/ssh/revoked_keys.krl' /etc/ssh/sshd_config; then
    echo 'RevokedKeys /etc/ssh/revoked_keys.krl' | sudo tee -a /etc/ssh/sshd_config
fi"
      fi

      ssh_command="$ssh_command
sudo sshd -t && (sudo systemctl restart sshd || sudo systemctl restart ssh)"

      echo "⚙️  正在配置服务器 sshd_config 并重启 SSH 服务..."
      if ssh "$server_target" "$ssh_command"; then
        echo "✅ 部署完成！目标服务器 $server_target 现在可以验证该 CA 签发的证书。"
      else
        echo "❌ 远程配置过程中出现问题，请检查服务器是否支持 sudo 权限。"
      fi
      ;;
    2)
      local pub_key_content
      pub_key_content=$(tr -d '\r\n' < "$CA_PUB")
      local has_krl="no"
      if [ -f "$KRL_PATH" ]; then
        has_krl="yes"
      fi

      local manual_command
      manual_command="echo \"$pub_key_content\" | sudo tee /etc/ssh/ca.pub > /dev/null
sudo chmod 644 /etc/ssh/ca.pub
sudo chown root:root /etc/ssh/ca.pub
if ! grep -qxF 'TrustedUserCAKeys /etc/ssh/ca.pub' /etc/ssh/sshd_config; then
    echo 'TrustedUserCAKeys /etc/ssh/ca.pub' | sudo tee -a /etc/ssh/sshd_config
fi"

      if [ "$has_krl" = "yes" ]; then
        manual_command="$manual_command

# 安装 KRL（revoked_keys.krl）：请先在本机将 KRL 上传到 /tmp/revoked_keys.krl，再执行：
sudo mv /tmp/revoked_keys.krl /etc/ssh/revoked_keys.krl
sudo chmod 644 /etc/ssh/revoked_keys.krl
sudo chown root:root /etc/ssh/revoked_keys.krl
if ! grep -qxF 'RevokedKeys /etc/ssh/revoked_keys.krl' /etc/ssh/sshd_config; then
    echo 'RevokedKeys /etc/ssh/revoked_keys.krl' | sudo tee -a /etc/ssh/sshd_config
fi"
      fi

      manual_command="$manual_command

sudo sshd -t && (sudo systemctl restart sshd || sudo systemctl restart ssh)"

      if [ "$has_krl" = "yes" ]; then
        echo ""
        echo "[KRL] 本机先执行（上传 KRL 到服务器临时目录）:"
        echo "scp \"$KRL_PATH\" <user@host>:/tmp/revoked_keys.krl"
      fi

      echo ""
      echo "✅ 请将以下命令复制到目标服务器执行:"
      echo "--------------------------------------------------"
      echo "$manual_command"
      echo "--------------------------------------------------"
      echo "💡 执行完毕后，该服务器将完全信任您签发的 SSH 证书。"
      ;;
    *)
      echo "❌ 无效的选择，操作已取消。"
      ;;
  esac
}

# --- 主循环 ---

ensure_workspace

while true; do
  show_menu
  printf "请选择操作 [1-6]: "
  choice=""
  if ! IFS= read -r choice; then
    echo ""
    echo "👋 再见，已退出。"
    exit 0
  fi

  case "$choice" in
    1) create_ca ;;
    2) issue_cert ;;
    3) list_certs ;;
    4) revoke_key ;;
    5) deploy_ca ;;
    6)
      echo "👋 再见，已退出。"
      exit 0
      ;;
    *)
      echo "❌ 无效选择，请输入 1 到 6 之间的数字。"
      ;;
  esac
done
