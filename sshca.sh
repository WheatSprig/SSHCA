#!/bin/bash
# SSH CA 管理脚本
# 功能：初始化CA、签发证书、查看证书、吊销证书

CA_DIR="$HOME/.ssh/ca"
CA_KEY="$CA_DIR/ssh_ca"
CA_PUB="$CA_KEY.pub"
REVOKED="$CA_DIR/revoked_keys"

mkdir -p "$CA_DIR"

init_ca() {
    if [ -f "$CA_KEY" ]; then
        echo "❌ CA 已存在: $CA_KEY"
        exit 1
    fi
    ssh-keygen -f "$CA_KEY" -C "ssh-ca" -N ""
    echo "✅ CA 创建完成: $CA_KEY"
}

sign_cert() {
    local keyfile="$1"
    local identity="$2"
    local usernames="$3"
    local validity="${4:-+52w}"

    if [ ! -f "$CA_KEY" ]; then
        echo "❌ 请先执行 init"
        exit 1
    fi

    if [ ! -f "$keyfile" ]; then
        echo "🔑 未找到 $keyfile，正在生成新密钥..."
        ssh-keygen -f "$keyfile" -C "$identity" -N ""
    fi

    ssh-keygen -s "$CA_KEY" -I "$identity" -n "$usernames" -V "$validity" "$keyfile.pub"
    echo "✅ 签发完成: $keyfile-cert.pub"
}

list_certs() {
    ls -l ~/.ssh/*-cert.pub 2>/dev/null || echo "（暂无证书）"
}

revoke_cert() {
    local cert="$1"
    if [ ! -f "$cert" ]; then
        echo "❌ 未找到证书: $cert"
        exit 1
    fi
    ssh-keygen -k -f "$REVOKED" "$cert"
    echo "✅ 已吊销: $cert"
}

case "$1" in
    init) init_ca ;;
    sign) sign_cert "$2" "$3" "$4" "$5" ;;
    list) list_certs ;;
    revoke) revoke_cert "$2" ;;
    *)
        echo "用法: $0 {init|sign <keyfile> <identity> <usernames> [validity]|list|revoke <cert>}"
        ;;
esac
