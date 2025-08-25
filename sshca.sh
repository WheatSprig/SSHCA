#!/bin/bash
# 交互式 SSH CA 管理脚本

CA_DIR="$HOME/.ssh/ca"
CA_KEY="$CA_DIR/ssh_ca"
CA_PUB="$CA_KEY.pub"
REVOKED="$CA_DIR/revoked_keys"

mkdir -p "$CA_DIR"

init_ca() {
    if [ -f "$CA_KEY" ]; then
        echo "❌ CA 已存在: $CA_KEY"
        return
    fi
    ssh-keygen -f "$CA_KEY" -C "ssh-ca" -N ""
    echo "✅ CA 创建完成: $CA_KEY"
}

sign_cert() {
    read -p "请输入密钥文件路径（默认: ~/.ssh/id_rsa）: " keyfile
    keyfile=${keyfile:-$HOME/.ssh/id_rsa}

    read -p "请输入证书标识 (identity): " identity
    read -p "请输入允许的用户名（逗号分隔）: " usernames
    read -p "请输入有效期 (默认 +52w): " validity
    validity=${validity:-+52w}

    if [ ! -f "$keyfile" ]; then
        echo "🔑 未找到 $keyfile，正在生成新密钥..."
        ssh-keygen -f "$keyfile" -C "$identity" -N ""
    fi

    ssh-keygen -s "$CA_KEY" -I "$identity" -n "$usernames" -V "$validity" "$keyfile.pub"
    echo "✅ 签发完成: $keyfile-cert.pub"
}

list_certs() {
    echo "📜 当前证书："
    ls -l ~/.ssh/*-cert.pub 2>/dev/null || echo "（暂无证书）"
}

revoke_cert() {
    read -p "请输入要吊销的证书路径: " cert
    if [ ! -f "$cert" ]; then
        echo "❌ 未找到证书: $cert"
        return
    fi
    ssh-keygen -k -f "$REVOKED" "$cert"
    echo "✅ 已吊销: $cert"
}

while true; do
    echo ""
    echo "====== SSH CA 管理工具 ======"
    echo "1) 初始化 CA"
    echo "2) 签发证书"
    echo "3) 查看证书"
    echo "4) 吊销证书"
    echo "5) 退出"
    echo "============================="
    read -p "请选择操作: " choice

    case "$choice" in
        1) init_ca ;;
        2) sign_cert ;;
        3) list_certs ;;
        4) revoke_cert ;;
        5) echo "退出"; break ;;
        *) echo "❌ 无效选择" ;;
    esac
done
