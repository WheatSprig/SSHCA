param([string]$Workspace = ".\ssh_ca_data")
# sshca.ps1
# encoding: utf-8 (BOM)
# PowerShell 脚本，用于管理 SSH 证书颁发机构 (CA)
# 版本: v3  (集成安全权限、Agent 联动与安全部署)
# 作者: 麦穗 (https://maisuier.com)
# 说明: 该脚本提供一个交互式菜单，简化 SSH CA 的创建、证书签发、吊销以及安全部署操作。
# 依赖: 需要在系统中安装 OpenSSH，并确保 ssh-keygen 可用。

# --- 全局配置 ---
$global:workspace = $Workspace
$global:caKeyPath = Join-Path $workspace "ca_key"
$global:caPubKeyPath = Join-Path $workspace "ca_key.pub"
$global:revokedKeysPath = Join-Path $workspace "revoked_keys.krl"
$global:certsLogPath = Join-Path $workspace "issued_certs.csv"

# --- 辅助函数：设置 Windows 下的 SSH 密钥严格权限 (等效 chmod 600) ---
function Set-SecureKeyPermission {
    param (
        [Parameter(Mandatory=$true)]
        [string]$Path
    )
    
    if (-not (Test-Path $Path)) { return }

    # 获取当前用户的身份
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    try{

        # 首选方案：尝试使用原生 PowerShell ACL 管理
        $acl = Get-Acl $Path

        # 禁用权限继承，并删除已继承的规则
        $acl.SetAccessRuleProtection($true, $false)

        # 清除现有的所有显式规则
        $acl.Access | ForEach-Object { $acl.RemoveAccessRule($_) } | Out-Null

        # 添加仅限当前用户的完全控制规则
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($currentUser, "FullControl", "Allow")
        $acl.AddAccessRule($rule)

        # 应用新的安全描述符
        #Set-Acl -Path $Path -AclObject $acl
        Set-Acl -Path $Path -AclObject $acl -ErrorAction Stop
        Write-Host "🔒 已将 $Path 的权限限制为仅当前用户 ($currentUser) 可读写。" -ForegroundColor Cyan
    }catch {
        # 捕获异常，进入兜底方案
        Write-Host "⚠️ Set-Acl 遇到特权限制，自动降级使用 icacls 兜底处理..." -ForegroundColor DarkYellow
        
        try {
            # 移除所有继承的权限 (相当于断开与父文件夹的权限关联)
            icacls.exe $Path /inheritance:r /q | Out-Null
            
            # 仅赋予当前用户完全控制权限 (F)
            icacls.exe $Path /grant:r "$($currentUser):(F)" /q | Out-Null
            
            # 清理可能残留的内置系统组显式权限 (防患于未然)
            icacls.exe $Path /remove "NT AUTHORITY\SYSTEM" /q | Out-Null
            icacls.exe $Path /remove "BUILTIN\Administrators" /q | Out-Null
            icacls.exe $Path /remove "Everyone" /q | Out-Null

            Write-Host "🔒 已使用 icacls 将 $Path 的权限限制为仅当前用户 ($currentUser) 可读写。" -ForegroundColor Cyan
        } catch {
            Write-Host "❌ 兜底失败：无法修改 $Path 的权限，请检查文件是否被占用或尝试以管理员身份运行。" -ForegroundColor Red
        }
    }
    
}

# --- 辅助函数：获取并验证用户输入 ---
function Get-ValidatedInput {
    param(
        [Parameter(Mandatory=$true)]
        [string]$Prompt,
        [string]$DefaultValue,
        [scriptblock]$ValidationScript,
        [string]$FailureMessage = "❌ 输入无效，请重试。"
    )

    $finalPrompt = $Prompt
    if (-not [string]::IsNullOrEmpty($DefaultValue)) {
        $finalPrompt += " [默认: $DefaultValue]"
    }
    $finalPrompt += ": "

    while ($true) {
        $userInput = Read-Host -Prompt $finalPrompt
        
        if ([string]::IsNullOrEmpty($userInput) -and -not [string]::IsNullOrEmpty($DefaultValue)) {
            $userInput = $DefaultValue
        }
        
        if ($null -eq $ValidationScript) {
            return $userInput
        } else {
            $result = & {
                param($inputobject)
                $_ = $inputobject
                & $ValidationScript $inputobject
            } $userInput

            if ($result) { return $userInput }
        }
        
        Write-Host $FailureMessage -ForegroundColor Red
    }
}

# --- 主菜单函数 ---
function Show-Menu {
    Write-Host "`n===================== SSH CA 管理工具 (v3) =====================" -ForegroundColor Cyan
    Write-Host " 1. 创建新的 CA (证书颁发机构)"
    Write-Host " 2. 签发短效用户证书 (并加载至 Agent)"
    Write-Host " 3. 查看已签发的证书记录"
    Write-Host " 4. 吊销用户公钥 (生成 KRL 列表)"
    Write-Host " 5. 部署 CA 公钥到目标服务器"
    Write-Host " 6. 退出"
    Write-Host "=================================================================="
}

# --- 初始化工作区 ---
function Initialize-Workspace {
    if (-not (Test-Path $global:workspace)) {
        Write-Host "🔧 首次运行，正在创建工作区目录: $($global:workspace)" -ForegroundColor Yellow
        New-Item -ItemType Directory -Path $global:workspace | Out-Null
    }
    if (-not (Test-Path $global:certsLogPath)) {
        "ID,Principals,PublicKeyPath,CertPath,Validity,Status" | Out-File -FilePath $global:certsLogPath -Encoding utf8
    }
}

# --- 1. 创建 CA ---
function Create-CA {
    Write-Host "`n--- 创建新的 CA ---" -ForegroundColor Green
    if (Test-Path $global:caKeyPath) {
        Write-Host "⚠️ CA 私钥已存在于 $($global:caKeyPath)。" -ForegroundColor Yellow
        $confirm = Read-Host "确定要覆盖吗? 这将使之前签发的所有证书失效！(y/n)"
        if ($confirm -notmatch '^[Yy]') {
            Write-Host "❌ 操作已取消。" -ForegroundColor Red
            return
        }
    }
    
    Write-Host "🔑 请为 CA 根密钥设置一个强密码 (Passphrase):" -ForegroundColor Cyan
    # 移除了 -N "" 参数，强制用户设置密码，保障极高安全性
    ssh-keygen -t ed25519 -f $global:caKeyPath -C "ssh-ca-root-$(Get-Date -Format 'yyyy-MM-dd')" -q
    
    if ($?) {
        # 立即应用严格权限控制
        Set-SecureKeyPermission -Path $global:caKeyPath
        
        Write-Host "✅ CA 已成功生成:" -ForegroundColor Green
        Write-Host "   私钥: $($global:caKeyPath)"
        Write-Host "   公钥: $($global:caPubKeyPath)"
        Write-Host "💡 请妥善保管您的私钥，不要泄露。" -ForegroundColor Cyan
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

    $defaultKeyPath = Join-Path $env:USERPROFILE ".ssh\id_ed25519.pub"
    $keyPath = Get-ValidatedInput `
        -Prompt "请输入用户公钥的路径" `
        -DefaultValue $defaultKeyPath `
        -ValidationScript { Test-Path $inputobject -PathType Leaf } `
        -FailureMessage "❌ 错误: 文件不存在或不是一个有效的文件路径。"

    $keyFileName = Split-Path $keyPath -Leaf
    $keyDir = Split-Path $keyPath -Parent
    $certPath = Join-Path $keyDir "$($keyFileName.Replace('.pub', ''))-cert.pub"

    $principals = Get-ValidatedInput `
        -Prompt "请输入允许登录的用户名 (多个用逗号隔开，例如 root,ubuntu)" `
        -ValidationScript { -not [string]::IsNullOrWhiteSpace($_) } `
        -FailureMessage "❌ 错误: 用户名不能为空。"
    
    # 默认有效期改为 8 小时
    $validity = Get-ValidatedInput `
        -Prompt "请输入证书有效期 (短效更安全)" `
        -DefaultValue "+8h"
    
    $certId = "cert-$(Get-Random)-$(Get-Date -Format yyyyMMddHHmmss)"
    
    ssh-keygen -s $global:caKeyPath -I $certId -n $principals -V $validity $keyPath
    
    if ($?) {
        Write-Host "✅ 证书已成功签发: $certPath" -ForegroundColor Green
        
        $logEntry = [pscustomobject]@{
            ID = $certId
            Principals = $principals
            PublicKeyPath = $keyPath
            CertPath = $certPath
            Validity = $validity
            Status = "Active"
        }
        $logEntry | Export-Csv -Path $global:certsLogPath -Append -NoTypeInformation -Encoding utf8

        # --- SSH Agent 自动联动模块 ---
        $agentService = Get-Service -Name ssh-agent -ErrorAction SilentlyContinue
        if ($null -ne $agentService -and $agentService.Status -ne 'Running') {
            Write-Host "⚙️ 正在尝试启动 Windows ssh-agent 服务..." -ForegroundColor Yellow
            try {
                Set-Service -Name ssh-agent -StartupType Automatic -ErrorAction Stop
                Start-Service -Name ssh-agent -ErrorAction Stop
            } catch {
                Write-Host "⚠️ 无法自动启动 ssh-agent，如果需要免密体验，请以管理员身份运行 PowerShell 并执行: Start-Service ssh-agent" -ForegroundColor Red
            }
        }

        if ((Get-Service -Name ssh-agent -ErrorAction SilentlyContinue).Status -eq 'Running') {
            $privateKeyPath = $keyPath.Replace(".pub", "")
            if (Test-Path $privateKeyPath) {
                Write-Host "🔑 正在将私钥及证书加载到 SSH Agent..." -ForegroundColor Cyan
                ssh-add $privateKeyPath
                Write-Host "🎉 联动完成！在证书过期前，你可以直接免密码连接目标服务器了。" -ForegroundColor Green
            }
        }
    } else {
        Write-Host "❌ 证书签发失败。" -ForegroundColor Red
    }
}

# --- 3. 查看证书记录 ---
function List-Certs {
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
        Write-Host "💡 请注意：你需要将该 KRL 文件部署到服务器才能真正生效。" -ForegroundColor Cyan
        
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

# --- 5. 部署 CA 到目标服务器 ---
function Deploy-CAToServer {
    Write-Host "`n--- 部署 CA 到目标服务器 ---" -ForegroundColor Green
    
    if (-not (Test-Path $global:caPubKeyPath)) {
        Write-Host "❌ CA 公钥不存在，请先执行选项 '1' 创建 CA。" -ForegroundColor Red
        return
    }

    Write-Host "请选择部署方式:"
    Write-Host " 1. 自动部署 (通过 scp/ssh 直接连接目标服务器推送)"
    Write-Host " 2. 手动部署 (生成一键配置命令并复制到剪贴板，适用于网页终端或全新服务器)"
    $deployChoice = Read-Host "请输入 [1-2]"

    if ($deployChoice -eq '1') {
        Write-Host "💡 该操作仅会将【公钥】推送到服务器，您的私钥绝对安全。" -ForegroundColor Cyan
        $serverTarget = Get-ValidatedInput -Prompt "请输入目标服务器地址 (例如 root@192.168.1.100)" -ValidationScript { -not [string]::IsNullOrWhiteSpace($_) }
        
        Write-Host "🚀 正在通过 scp 上传 CA 公钥到临时目录..."
        scp $global:caPubKeyPath "$serverTarget`:/tmp/ca.pub"
        
        if (-not $?) {
            Write-Host "❌ 连接服务器或上传文件失败，请确认您当前有权访问该服务器。" -ForegroundColor Red
            return
        }

        $hasKrl = Test-Path $global:revokedKeysPath

        if ($hasKrl) {
            Write-Host "吊销列表(KRL): $($global:revokedKeysPath)" -ForegroundColor Cyan
            scp $global:revokedKeysPath "$serverTarget`:/tmp/revoked_keys.krl"
            if (-not $?) {
                Write-Host "❌ KRL 上传失败。" -ForegroundColor Red
                return
            }
        }

        $sshCommand = @"
sudo mv /tmp/ca.pub /etc/ssh/ca.pub
sudo chmod 644 /etc/ssh/ca.pub
sudo chown root:root /etc/ssh/ca.pub
if ! grep -qxF 'TrustedUserCAKeys /etc/ssh/ca.pub' /etc/ssh/sshd_config; then
    echo 'TrustedUserCAKeys /etc/ssh/ca.pub' | sudo tee -a /etc/ssh/sshd_config
fi
"@
        if ($hasKrl) {
            $sshCommand += @"

sudo mv /tmp/revoked_keys.krl /etc/ssh/revoked_keys.krl
sudo chmod 644 /etc/ssh/revoked_keys.krl
sudo chown root:root /etc/ssh/revoked_keys.krl
if ! grep -qxF 'RevokedKeys /etc/ssh/revoked_keys.krl' /etc/ssh/sshd_config; then
    echo 'RevokedKeys /etc/ssh/revoked_keys.krl' | sudo tee -a /etc/ssh/sshd_config
fi
"@
        }
        $sshCommand += @"

sudo sshd -t && (sudo systemctl restart sshd || sudo systemctl restart ssh)
"@
        
        Write-Host "⚙️ 正在配置服务器 sshd_config 并重启 SSH 服务..."
        ssh $serverTarget $sshCommand
        
        if ($?) {
            Write-Host "✅ 部署完成！目标服务器 $serverTarget 现在已无缝信任此 CA 签发的证书。" -ForegroundColor Green
        } else {
            Write-Host "❌ 部署配置过程中出现问题，请检查服务器是否支持 sudo 权限。" -ForegroundColor Red
        }

    } elseif ($deployChoice -eq '2') {
        # Read CA public key
        $pubKeyContent = (Get-Content -Path $global:caPubKeyPath -Raw).Trim()
        $hasKrl = Test-Path $global:revokedKeysPath
        
        $manualCommand = @"
echo "$pubKeyContent" | sudo tee /etc/ssh/ca.pub > /dev/null
sudo chmod 644 /etc/ssh/ca.pub
sudo chown root:root /etc/ssh/ca.pub
if ! grep -qxF 'TrustedUserCAKeys /etc/ssh/ca.pub' /etc/ssh/sshd_config; then
    echo 'TrustedUserCAKeys /etc/ssh/ca.pub' | sudo tee -a /etc/ssh/sshd_config
fi
"@
        if ($hasKrl) {
            $manualCommand += @"

# 安装 KRL（revoked_keys.krl）：请先在本机将 KRL 上传到 /tmp/revoked_keys.krl，再执行：
sudo mv /tmp/revoked_keys.krl /etc/ssh/revoked_keys.krl
sudo chmod 644 /etc/ssh/revoked_keys.krl
sudo chown root:root /etc/ssh/revoked_keys.krl
if ! grep -qxF 'RevokedKeys /etc/ssh/revoked_keys.krl' /etc/ssh/sshd_config; then
    echo 'RevokedKeys /etc/ssh/revoked_keys.krl' | sudo tee -a /etc/ssh/sshd_config
fi
"@
        }
        $manualCommand += @"

sudo sshd -t && (sudo systemctl restart sshd || sudo systemctl restart ssh)
"@

        if ($hasKrl) {
            Write-Host "" -ForegroundColor Cyan
            Write-Host "[KRL] 请先在本机执行以下命令上传 KRL 到服务器临时目录（再执行下方服务端命令）：" -ForegroundColor Yellow
            Write-Host ("scp `"$($global:revokedKeysPath)`" <user@host>:/tmp/revoked_keys.krl") -ForegroundColor DarkGray
        }

        try {
            Set-Clipboard -Value $manualCommand
        } catch {
            Write-Host "(Clipboard unavailable, command printed below.)" -ForegroundColor Yellow
        }
        
        Write-Host "`n✅ 服务端部署命令已成功复制到您的剪贴板！" -ForegroundColor Green
        Write-Host "请登录您的目标服务器（例如通过云服务商网页终端），直接粘贴并回车执行下方服务端命令。" -ForegroundColor Cyan
        Write-Host "--------------------------------------------------"
        Write-Host $manualCommand -ForegroundColor DarkGray
        Write-Host "--------------------------------------------------"
        Write-Host "💡 注意：剪贴板中仅包含服务端命令；若上方提示了本机 scp KRL 命令，请先在本机单独执行。执行完毕后，该服务器即可信任您签发的 SSH 证书。" -ForegroundColor Cyan

    } else {
        Write-Host "❌ 无效的选择，已取消操作。" -ForegroundColor Red
    }
}

# --- 主循环 ---
Initialize-Workspace
while ($true) {
    Show-Menu
    $choice = Read-Host "请选择操作 [1-6]"
    
    try { Clear-Host } catch {}
    
    switch ($choice) {
        '1' { Create-CA }
        '2' { Issue-Cert }
        '3' { List-Certs }
        '4' { Revoke-Key }
        '5' { Deploy-CAToServer }
        '6' { 
            Write-Host "👋 已退出。"
            return 
        }
        default { Write-Host "❌ 无效选择，请输入 1 到 6 之间的数字。" -ForegroundColor Red }
    }
}