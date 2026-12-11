#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $root 'sshca.ps1'
if (-not (Test-Path -LiteralPath $target)) { Write-Error "MISSING_TARGET: $target"; exit 1 }

$tmp = Join-Path $env:TEMP ("sshca-menu-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$real = Join-Path $root 'ssh_ca_data'
$before = if (Test-Path -LiteralPath $real) { Get-ChildItem -LiteralPath $real -Force | Select-Object Name,Length,LastWriteTimeUtc | ConvertTo-Json -Compress } else { '' }
try {
  # 9=invalid, 3=view logs(empty), 4=revoke(no CA), 5=deploy(no CA key), 6=exit
  $inputs = @('9','3','4','5','6')
  $out = $inputs | & powershell -NoProfile -ExecutionPolicy Bypass -File $target -Workspace $tmp 2>&1 | Out-String
  $exit = $LASTEXITCODE
  $after = if (Test-Path -LiteralPath $real) { Get-ChildItem -LiteralPath $real -Force | Select-Object Name,Length,LastWriteTimeUtc | ConvertTo-Json -Compress } else { '' }

  if ($exit -ne 0) { throw "MENU_EXIT_CODE_$exit`n$out" }
  if ($before -ne $after) { throw "REAL_SSH_CA_DATA_CHANGED`nBEFORE=$before`nAFTER=$after" }
  if ($out -notmatch '无效') { throw "ASSERT_INVALID_CHOICE_MISSING`n$out" }
  if ($out -notmatch '找不到 CA 私钥') { throw "ASSERT_REVOKE_NO_CA_MISSING`n$out" }
  if ($out -notmatch 'CA 公钥不存在') { throw "ASSERT_DEPLOY_NO_CA_MISSING`n$out" }
  if ($out -notmatch '退出|Bye|再见') { throw "ASSERT_EXIT_MISSING`n$out" }
  'MENU_SMOKE_OK'
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}