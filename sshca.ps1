$CA_DIR = "$HOME\.ssh\ca"
$CA_KEY = "$CA_DIR\ssh_ca"
$CA_PUB = "$CA_KEY.pub"
$REVOKED = "$CA_DIR\revoked_keys"

if (!(Test-Path $CA_DIR)) {
    New-Item -ItemType Directory -Path $CA_DIR | Out-Null
}

function Init-CA {
    if (Test-Path $CA_KEY) {
        Write-Host "❌ CA 已存在: $CA_KEY"
        return
    }
    ssh-keygen -f $CA_KEY -C "ssh-ca"
    Write-Host "✅ CA 创建完成: $CA_KEY"
}

function Sign-Cert {
    $keyfile = Read-Host "请输入密钥文件路径 (默认: $HOME\.ssh\id_rsa)"
    if ([string]::IsNullOrWhiteSpace($keyfile)) { $keyfile = "$HOME\.ssh\id_rsa" }

    $identity = Read-Host "请输入证书标识 (identity)"
    $usernames = Read-Host "请输入允许的用户名（逗号分隔）"
    $validity = Read-Host "请输入有效期 (默认 +52w)"
    if ([string]::IsNullOrWhiteSpace($validity)) { $validity = "+52w" }

    if (!(Test-Path $keyfile)) {
        Write-Host "🔑 未找到 $keyfile，正在生成新密钥..."
        ssh-keygen -f $keyfile -C $identity
    }

    ssh-keygen -s $CA_KEY -I $identity -n $usernames -V $validity "$keyfile.pub"
    Write-Host "✅ 签发完成: $keyfile-cert.pub"
}

function List-Certs {
    Write-Host "📜 当前证书："
    Get-ChildItem "$HOME\.ssh\*-cert.pub" -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Host $_.FullName
    }
}

function Revoke-Cert {
    $cert = Read-Host "请输入要吊销的证书路径"
    if (!(Test-Path $cert)) {
        Write-Host "❌ 未找到证书: $cert"
        return
    }
    ssh-keygen -k -f $REVOKED $cert
    Write-Host "✅ 已吊销: $cert"
}

while ($true) {
    Write-Host ""
    Write-Host "====== SSH CA 管理工具 ======"
    Write-Host "1) 初始化 CA"
    Write-Host "2) 签发证书"
    Write-Host "3) 查看证书"
    Write-Host "4) 吊销证书"
    Write-Host "5) 退出"
    Write-Host "============================="
    $choice = Read-Host "请选择操作"

    switch ($choice) {
        "1" { Init-CA }
        "2" { Sign-Cert }
        "3" { List-Certs }
        "4" { Revoke-Cert }
        "5" { break }
        default { Write-Host "❌ 无效选择" }
    }
}
