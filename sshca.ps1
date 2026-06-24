# sshca-v2.ps1
# encoding: gb18030
# PowerShell 脚本，用于管理 SSH 证书颁发机构 (CA)
# 版本: v2  (2025-08-25)
# 作者: 麦穗 (https://maisuier.com)
# 说明: 该脚本提供一个交互式菜单，简化 SSH CA 的创建、证书签发和吊销操作。
# 依赖: 需要在系统中安装 OpenSSH，并确保 ssh-keygen 可用。

# --- 全局配置 ---
# 使用一个工作区目录来集中管理所有CA相关文件，避免混乱
$global:workspace = ".\ssh_ca_data"
$global:caKeyPath = Join-Path $workspace "ca_key"
$global:caPubKeyPath = Join-Path $workspace "ca_key.pub"
$global:revokedKeysPath = Join-Path $workspace "revoked_keys.krl"
$global:certsLogPath = Join-Path $workspace "issued_certs.csv"

# --- 辅助函数：获取并验证用户输入 ---
# 这是一个可重用的函数，用于处理所有需要用户输入的场景
function Get-ValidatedInput {
    param(
        [Parameter(Mandatory=$true)]
        [string]$Prompt, # 提示信息
        
        [string]$DefaultValue, # 可选的默认值
        
        [scriptblock]$ValidationScript, # 可选的验证逻辑
        
        [string]$FailureMessage = "❌ 输入无效，请重试。" # 验证失败时的提示
    )

    $finalPrompt = $Prompt
    if (-not [string]::IsNullOrEmpty($DefaultValue)) {
        $finalPrompt += " [默认: $DefaultValue]"
    }
    $finalPrompt += ": "

    while ($true) {
        $userInput = Read-Host -Prompt $finalPrompt
        
        # 如果用户直接回车且有默认值，则使用默认值
        if ([string]::IsNullOrEmpty($userInput) -and -not [string]::IsNullOrEmpty($DefaultValue)) {
            $userInput = $DefaultValue
        }
        
        # 如果没有验证脚本，或者验证通过，则返回结果
        if ($null -eq $ValidationScript) {
            return $userInput
        } else {
            $result = & {
                param($inputobject)
                # 给 $_ 也赋值，兼容旧写法
                $_ = $inputobject
                & $ValidationScript $inputobject
            } $userInput

            if ($result) { return $userInput }
        }
        
        # 验证失败，显示错误信息并继续循环
        Write-Host $FailureMessage -ForegroundColor Red
    }
}

# --- 主菜单函数 ---
function Show-Menu {
    Write-Host "`n===================== SSH CA 管理工具 (v2) =====================" -ForegroundColor Cyan
    Write-Host " 1. 创建新的 CA (证书颁发机构)"
    Write-Host " 2. 签发用户证书"
    Write-Host " 3. 查看已签发的证书记录"
    Write-Host " 4. 吊销用户公钥"
    Write-Host " 5. 退出"
    Write-Host "=================================================================="
}

# --- 初始化工作区 ---
# 脚本启动时运行，确保所有需要的文件和目录都已准备好
function Initialize-Workspace {
    if (-not (Test-Path $global:workspace)) {
        Write-Host "🔧 首次运行，正在创建工作区目录: $($global:workspace)" -ForegroundColor Yellow
        New-Item -ItemType Directory -Path $global:workspace | Out-Null
    }
    if (-not (Test-Path $global:certsLogPath)) {
        # 创建一个CSV文件来记录所有签发的证书，便于管理
        "ID,Principals,PublicKeyPath,CertPath,ValidUntil,Status" | Out-File -FilePath $global:certsLogPath -Encoding utf8
    }
}

# --- 1. 创建 CA ---
function Create-CA {
    # ... (此函数与 v2 版本相同，此处省略以保持简洁) ...
    Write-Host "`n--- 创建新的 CA ---" -ForegroundColor Green
    if (Test-Path $global:caKeyPath) {
        Write-Host "⚠️ CA 私钥已存在于 $($global:caKeyPath)。" -ForegroundColor Yellow
        $confirm = Read-Host "确定要覆盖吗? 这将使之前签发的所有证书失效！(y/n)"
        if ($confirm -notmatch '^[Yy]') {
            Write-Host "❌ 操作已取消。" -ForegroundColor Red
            return
        }
    }
    ssh-keygen -t ed25519 -f $global:caKeyPath -C "ssh-ca-root-$(Get-Date -Format 'yyyy-MM-dd')" -N "" -q
    if ($?) {
        Write-Host "✅ CA 已成功生成:" -ForegroundColor Green
        Write-Host "   私钥: $($global:caKeyPath)"
        Write-Host "   公钥: $($global:caPubKeyPath)"
        Write-Host "💡 请将公钥内容部署到服务器的 sshd_config 中 (TrustedUserCAKeys)。" -ForegroundColor Cyan
    } else {
        Write-Host "❌ CA 生成失败。" -ForegroundColor Red
    }
}

# --- 2. 签发证书 ---
function Issue-Cert {
    Write-Host "`n--- 签发用户证书 ---" -ForegroundColor Green
    if (-not (Test-Path $global:caKeyPath)) {
        Write-Host "❌ 错误: 找不到 CA 私钥。请先执行选项 '1' 创建 CA。" -ForegroundColor Red
        return
    }

    # 使用新函数获取并验证公钥路径
    $defaultKeyPath = Join-Path $env:USERPROFILE ".ssh\id_ed25519.pub"
    $keyPath = Get-ValidatedInput `
        -Prompt "请输入用户公钥的路径" `
        -DefaultValue $defaultKeyPath `
        -ValidationScript { Test-Path $inputobject -PathType Leaf } `
        -FailureMessage "❌ 错误: 文件不存在或不是一个有效的文件路径。"

    # 从公钥路径推断出证书的保存路径
    $keyFileName = Split-Path $keyPath -Leaf
    $keyDir = Split-Path $keyPath -Parent
    $certPath = Join-Path $keyDir "$($keyFileName.Replace('.pub', ''))-cert.pub"

    # 使用新函数获取并验证用户名
    $principals = Get-ValidatedInput `
        -Prompt "请输入允许登录的用户名 (多个用逗号隔开)" `
        -ValidationScript { -not [string]::IsNullOrWhiteSpace($_) } `
        -FailureMessage "❌ 错误: 用户名不能为空。"
    
    # 使用新函数获取有效期，并提供默认值
    $validity = Get-ValidatedInput `
        -Prompt "请输入证书有效期 (例如: +8h, +30d, +52w)" `
        -DefaultValue "+52w"
    
    $certId = "cert-$(Get-Random)-$(Get-Date -Format yyyyMMddHHmmss)"
    
    ssh-keygen -s $global:caKeyPath -I $certId -n $principals -V $validity $keyPath
    
    if ($?) {
        Write-Host "✅ 证书已成功签发: $certPath" -ForegroundColor Green
        $validUntil = (Get-Date).AddDays(364).ToString("yyyy-MM-dd")
        $logEntry = [pscustomobject]@{
            ID = $certId
            Principals = $principals
            PublicKeyPath = $keyPath
            CertPath = $certPath
            ValidUntil = $validUntil
            Status = "Active"
        }
        $logEntry | Export-Csv -Path $global:certsLogPath -Append -NoTypeInformation -Encoding utf8
    } else {
        Write-Host "❌ 证书签发失败。" -ForegroundColor Red
    }
}

# --- 3. 查看证书记录 ---
function List-Certs {
    # ... (此函数与 v2 版本相同) ...
    Write-Host "`n--- 查看已签发的证书记录 ---" -ForegroundColor Green
    if (-not (Test-Path $global:certsLogPath)) {
        Write-Host "❌ 找不到证书记录文件。" -ForegroundColor Red
        return
    }
    Import-Csv -Path $global:certsLogPath | Format-Table -AutoSize
}

# --- 4. 吊销公钥 ---
function Revoke-Key {
    Write-Host "`n--- 吊销用户公钥 ---" -ForegroundColor Green
    if (-not (Test-Path $global:caKeyPath)) {
        Write-Host "❌ 错误: 找不到 CA 私钥。无法执行吊销操作。" -ForegroundColor Red
        return
    }

    # 使用新函数获取并验证公钥路径
    $pubKeyToRevoke = Get-ValidatedInput `
        -Prompt "请输入要吊销的【公钥】文件路径" `
        -ValidationScript { Test-Path $_ -PathType Leaf } `
        -FailureMessage "❌ 错误: 文件不存在或不是一个有效的文件路径。"

    if (Test-Path $global:revokedKeysPath) {
        ssh-keygen -u -f $global:revokedKeysPath $pubKeyToRevoke
    } else {
        ssh-keygen -k -f $global:revokedKeysPath $pubKeyToRevoke
    }

    if ($?) {
        Write-Host "✅ 公钥已添加到吊销列表: $($global:revokedKeysPath)" -ForegroundColor Green
        Write-Host "💡 请将该KRL文件部署到服务器，并在 sshd_config 中配置 (RevocationFile)。" -ForegroundColor Cyan
        
        $records = Import-Csv -Path $global:certsLogPath
        $records | ForEach-Object {
            if ($_.PublicKeyPath -eq $pubKeyToRevoke) {
                $_.Status = "Revoked"
            }
        }
        $records | Export-Csv -Path $global:certsLogPath -NoTypeInformation -Encoding utf8 -Force
    } else {
        Write-Host "❌ 吊销失败。" -ForegroundColor Red
    }
}

# --- 主循环 ---
Initialize-Workspace
while ($true) {
    Show-Menu
    $choice = Read-Host "请选择操作 [1-5]"
    
    # 清理屏幕，让界面更干净
    Clear-Host
    
    switch ($choice) {
        '1' { Create-CA }
        '2' { Issue-Cert }
        '3' { List-Certs }
        '4' { Revoke-Key }
        '5' { 
            Write-Host "👋 已退出。"
            return 
        }
        default { Write-Host "❌ 无效选择，请输入 1 到 5 之间的数字。" -ForegroundColor Red }
    }
}