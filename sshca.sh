#!/bin/bash
# sshca.sh

show_menu() {
  echo "================ SSH CA 管理工具 ================"
  echo "1. 创建新的 CA (ca_key, ca_pub)"
  echo "2. 签发证书（使用已有私钥或生成新私钥）"
  echo "3. 查看已签发的证书"
  echo "4. 吊销某个证书"
  echo "5. 退出"
  echo "================================================"
}

create_ca() {
  ssh-keygen -t ed25519 -f ca_key -C "ssh-ca"
  echo "✅ CA 已生成: ca_key / ca_key.pub"
}

issue_cert() {
  read -p "使用已有私钥? (y/n): " use_existing
  if [ "$use_existing" = "y" ]; then
    read -p "请输入私钥路径: " key_path
  else
    read -p "请输入新私钥文件名 (例如 id_ed25519): " key_path
    ssh-keygen -t ed25519 -f "$key_path"
  fi
  read -p "请输入允许登录的用户名（多个用逗号隔开）: " usernames
  cert_name="${key_path}-cert.pub"
  ssh-keygen -s ca_key -I "user-$(date +%Y%m%d%H%M%S)" -n "$usernames" -V +52w "${key_path}.pub"
  echo "✅ 证书已签发: $cert_name"
}

list_certs() {
  for f in *-cert.pub; do
    [ -f "$f" ] || continue
    echo "📜 $f"
    ssh-keygen -L -f "$f"
  done
}

revoke_cert() {
  read -p "请输入要吊销的证书文件名: " cert_file
  if [ ! -f "$cert_file" ]; then
    echo "❌ 文件不存在"
    return
  fi
  ssh-keygen -k -f revoked_keys "$cert_file"
  echo "✅ 已吊销，更新 revoked_keys 文件"
}

while true; do
  show_menu
  read -p "请选择操作: " choice
  case $choice in
    1) create_ca ;;
    2) issue_cert ;;
    3) list_certs ;;
    4) revoke_cert ;;
    5) exit 0 ;;
    *) echo "❌ 无效选择" ;;
  esac
done
