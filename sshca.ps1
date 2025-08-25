param (
    [Parameter(Position=0)][string]$Command,
    [string]$KeyFile,
    [string]$Identity,
    [string]$Usernames,
    [string]$Validity = "+52w"
)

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
        exit 1
    }
    ssh-keygen -f $CA_KEY -C "ssh-ca"
    Write-Host "✅ CA 创建完成: $CA_KEY"
}

function Sign-Cert {
    param([string]$KeyFile, [string]$Identity, [string]$Usernames, [string]$Validity)

    if (!(Test-Path $CA_KEY)) {
        Write-Host "❌ 请先执行 init"
        exit 1
    }

    if (!(Test-Path $KeyFile)) {
        Write-Host "🔑 未找到 $KeyFile，正在生成新密钥..."
        ssh-keygen -f $KeyFile -C $Identity
    }

    ssh-keygen -s $CA_KEY -I $Identity -n $Usernames -V $Validity "$KeyFile.pub"
    Write-Host "✅ 签发完成: $KeyFile-cert.pub"
}

function List-Certs {
    Get-ChildItem "$HOME\.ssh\*-cert.pub" -ErrorAction SilentlyContinue
}

function Revoke-Cert {
    param([string]$Cert)
    if (!(Test-Path $Cert)) {
        Write-Host "❌ 未找到证书: $Cert"
        exit 1
    }
    ssh-keygen -k -f $REVOKED $Cert
    Write-Host "✅ 已吊销: $Cert"
}

switch ($Command) {
    "init"   { Init-CA }
    "sign"   { Sign-Cert $KeyFile $Identity $Usernames $Validity }
    "list"   { List-Certs }
    "revoke" { Revoke-Cert $KeyFile }
    default  {
        Write-Host "用法:"
        Write-Host "  init                         初始化CA"
        Write-Host "  sign <keyfile> <identity> <usernames> [validity]   签发证书"
        Write-Host "  list                         列出证书"
        Write-Host "  revoke <certfile>            吊销证书"
    }
}
