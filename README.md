# SSHCA

一个面向小团队/个人运维的 SSH CA（Certificate Authority）小工具：用一把受保护的 CA 私钥集中签发短期 SSH **用户证书**（user certificate），替代到处散落、长期有效的 `authorized_keys` 公钥管理。

适用场景：你有几台到几十台 Linux 服务器，希望用统一的 CA 签发可过期、可吊销、可审计的 SSH 登录证书。它不是堡垒机/身份平台，也不替代 Tailscale SSH 这类“托管身份 + 网络准入”方案；如果你已经在用 Tailscale SSH 且满意其策略模型，可以继续用它——本工具更适合需要离线/自管 CA、标准 OpenSSH 协议、最小依赖的场景。

## 功能概览

- 建立 CA（ed25519，私钥口令保护；Windows 下收紧 CA 私钥 ACL）
- 签发用户证书（默认有效期 `+8h`，可指定 principals）
- 查看已签发记录（`issued_certs.csv`）
- 吊销证书/公钥（维护 OpenSSH KRL，并回写记录状态）
- 部署 CA 公钥到服务器（自动 `scp`/`ssh` 或输出手动命令；若存在 KRL 则一并分发并配置 `RevokedKeys`）
- Windows 启动器：`sshca-startup.bat`（纯 ASCII，`/NoProfile -ExecutionPolicy Bypass`，通过 `%~dp0` 定位脚本，路径无关）

## 前置条件

### Windows（`sshca.ps1`）

- Windows 10/11
- OpenSSH 客户端工具可用：`ssh-keygen`、`ssh`、`scp`、`ssh-agent`
  - 可通过“可选功能”安装 OpenSSH Client，或安装 Git for Windows / 其他 OpenSSH 发行版
- PowerShell 5.1 或 PowerShell 7+（`pwsh`）

### Linux / macOS（`sshca.sh`）

- `bash`
- OpenSSH 客户端：`ssh-keygen`（签发/吊销必需），部署时还需要 `ssh`、`scp`

## 快速开始（PowerShell）

在仓库的 `Script` 目录执行：

```powershell
# 启动交互菜单（默认工作目录：.\ssh_ca_data）
powershell -NoProfile -ExecutionPolicy Bypass -File .\sshca.ps1

# 或指定独立工作目录（推荐用于测试/隔离环境）
powershell -NoProfile -ExecutionPolicy Bypass -File .\sshca.ps1 -Workspace .\my_ca_workspace
```

也可以双击/运行 `sshca-startup.bat`（等价于 `powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0sshca.ps1"`，通过 `%~dp0` 定位脚本，目录无关）。

### 菜单与流程

1. **创建新的 CA（证书颁发机构）**
   - 生成 `ca_key`（ed25519 私钥，要求设置 passphrase）与 `ca_key.pub`
   - Windows 下会收紧 `ca_key` 的 ACL（仅当前用户）
2. **签发短期用户证书（并自动加载 Agent）**
   - 输入用户公钥路径（默认 `~/.ssh/id_ed25519.pub`）
   - 输入 principals（允许登录的 Linux 用户名，逗号分隔，如 `root,ubuntu`）
   - 输入有效期（默认 `+8h`；支持 OpenSSH 时间格式，如 `+1h`、`+30m`、`+52w`）
   - 生成证书：`<私钥同目录>/<公钥文件名去掉 .pub>-cert.pub`（例如 `id_ed25519-cert.pub`）
   - 写入 `issued_certs.csv` 记录；若 Windows `ssh-agent` 可用，会尝试把对应私钥加入 agent
3. **查看已签发的证书记录**：以表格显示 `issued_certs.csv`
4. **吊销用户公钥（更新 KRL 列表）**
   - 输入要吊销的**公钥**文件路径
   - 生成/更新 `revoked_keys.krl`（OpenSSH KRL；已存在则用 `-u` 更新）
   - 将对应记录状态标记为 `Revoked`
   - 注意：吊销后必须把 KRL 分发到服务器并让 sshd 重新加载才会生效
5. **部署 CA 公钥到目标服务器**
   - 自动模式：通过 `scp` 上传 `ca.pub`（以及存在时的 `revoked_keys.krl`），再通过 `ssh` 写入 sshd 配置并重启 sshd（工具生成的命令会先执行 `sshd -t` 校验配置，失败则不重启）
   - 手动模式：输出可复制的服务端命令；若存在 KRL，会同时输出本机 `scp` KRL 的命令（剪贴板仅复制服务端命令，本机 `scp` KRL 命令需另行执行）
6. **退出**

## 服务端 sshd 配置

将 CA 公钥部署到服务器（例如 `/etc/ssh/ca.pub`），并在 `/etc/ssh/sshd_config` 中启用信任与吊销：

```sshdconfig
# 信任该 CA 签发的用户证书
TrustedUserCAKeys /etc/ssh/ca.pub

# 吊销列表（KRL）。吊销后必须把 KRL 同步到服务器，并 reload/restart sshd 才生效
RevokedKeys /etc/ssh/revoked_keys.krl
```

应用配置（按发行版选择）：

```bash
sudo sshd -t
sudo systemctl restart sshd || sudo systemctl restart ssh
```

> 工具自动/手动生成的部署命令也会先执行 `sudo sshd -t` 校验配置，校验失败时不会重启 sshd。

手动部署 KRL（当本地已生成 `revoked_keys.krl` 时）：

```bash
# 在本机执行：把 KRL 上传到服务器
scp ./ssh_ca_data/revoked_keys.krl <user@host>:/tmp/revoked_keys.krl

# 在服务器执行：安装 KRL 并让 sshd 读取
sudo mv /tmp/revoked_keys.krl /etc/ssh/revoked_keys.krl
sudo chmod 644 /etc/ssh/revoked_keys.krl
sudo chown root:root /etc/ssh/revoked_keys.krl

# 确保 sshd_config 包含（只需一次）
# RevokedKeys /etc/ssh/revoked_keys.krl
sudo sshd -t
sudo systemctl restart sshd || sudo systemctl restart ssh
```

### 可选：AuthorizedPrincipalsFile

当你希望把“证书允许的 principals”与“服务器本地账号”做更细的映射/约束时，可以使用 `AuthorizedPrincipalsFile`（本工具**不**自动管理该文件，需要管理员手工维护）：

```sshdconfig
TrustedUserCAKeys /etc/ssh/ca.pub
RevokedKeys /etc/ssh/revoked_keys.krl

# 示例：按登录用户读取 /etc/ssh/auth_principals/<user>
AuthorizedPrincipalsFile /etc/ssh/auth_principals/%u
```

示例（允许以 `deploy` 登录的证书 principals）：

```bash
sudo install -d -m 755 /etc/ssh/auth_principals
echo 'deploy' | sudo tee /etc/ssh/auth_principals/deploy
sudo chmod 644 /etc/ssh/auth_principals/deploy
sudo sshd -t && sudo systemctl reload sshd
```

只有当证书 principals、账号名、运维策略三者需要解耦时才建议启用；简单场景直接让证书 principals 与目标用户名一致即可。

## 客户端使用

签发后，证书默认与私钥在同一目录，且命名符合 OpenSSH 约定（`id_ed25519-cert.pub`）。多数情况下 `ssh` 会自动发现同名证书；显式指定更稳妥：

```bash
ssh -i ~/.ssh/id_ed25519 -o CertificateFile=~/.ssh/id_ed25519-cert.pub user@host
```

检查证书内容（有效期、principals、关键 ID）：

```bash
ssh-keygen -L -f ~/.ssh/id_ed25519-cert.pub
```

检查某个公钥/证书是否命中本地 KRL：

```bash
ssh-keygen -Q -f ./ssh_ca_data/revoked_keys.krl ~/.ssh/id_ed25519-cert.pub
```

Windows ssh-agent 注意事项：

- `sshca.ps1` 在签发成功后会尝试启动 `ssh-agent` 服务并执行 `ssh-add <私钥>`
- 若服务启动失败，请以管理员 PowerShell 执行：`Start-Service ssh-agent`（并按需 `Set-Service -Name ssh-agent -StartupType Automatic`）
- 使用 Windows OpenSSH 时，确保 `ssh`/`ssh-add` 来自同一套 OpenSSH（`Get-Command ssh,ssh-add`）

## 数据目录（`ssh_ca_data/`）

默认工作目录为 `./ssh_ca_data`（可通过 `-Workspace` / `--workspace` 指定）。其中包含敏感材料：

| 文件 | 说明 | 是否敏感 |
| --- | --- | --- |
| `ca_key` | CA 私钥（ed25519，带 passphrase） | **是，绝不提交/泄露** |
| `ca_key.pub` | CA 公钥（部署到服务器的 `/etc/ssh/ca.pub`） | 否（仍建议按需分发） |
| `issued_certs.csv` | 签发记录（ID、principals、公钥路径、证书路径、有效期、状态） | 含内部信息，谨慎处理 |
| `revoked_keys.krl` | OpenSSH KRL 吊销列表 | 否（需分发到服务器） |

仓库已通过 `.gitignore` 忽略 `ssh_ca_data/*`；请勿移除该规则，勿提交任何私钥或真实签发记录。

## `sshca.sh` 用法（Bash）

`sshca.sh` 提供与 `sshca.ps1` 对应的同等核心闭环（建 CA / 签发 / 查看 / 吊销 / 部署），适用于 Linux/macOS（或 WSL/Git Bash）环境：

```bash
# 默认工作目录：./ssh_ca_data
bash ./sshca.sh

# 指定工作目录
bash ./sshca.sh --workspace ./my_ca_workspace
```

行为与 PowerShell 版本对齐：同样的工作目录结构（`ca_key`、`ca_key.pub`、`issued_certs.csv`、`revoked_keys.krl`）、默认有效期 `+8h`、principals 校验、KRL 更新（`-k/-u`）、以及部署时的 `TrustedUserCAKeys` / `RevokedKeys` 配置。以脚本内菜单提示为准。

## 编码策略

| 文件 | 编码 / 换行 | 说明 |
| --- | --- | --- |
| `sshca.ps1` | UTF-8 with BOM | 兼容 Windows PowerShell 5.1 与 PowerShell 7 |
| `sshca.sh` | UTF-8（无 BOM）+ LF | Linux/macOS shell 友好 |
| `sshca-startup.bat` | 纯 ASCII | 避免 cmd/控制台代码页导致的启动乱码 |
| `README.md` | UTF-8（无 BOM） | 文档默认 UTF-8 |

仓库可通过 `.vscode/settings.json` / `.gitattributes` 固化编辑器与换行策略；修改脚本时请保持上述约定。

## 安全提示

- CA 私钥（`ca_key`）必须设置强 passphrase，并离线/最小权限保管；不要复制到服务器。
- 证书使用短有效期（默认 `+8h`），过期即失效，降低泄露窗口。
- principals 遵循最小授权（只给实际需要登录的用户名，不要滥用通配）。
- 吊销只更新本地 KRL 不够：必须把 `revoked_keys.krl` 分发到目标服务器并 `reload/restart sshd`。
- 签发前后用 `ssh-keygen -L -f <证书>` 核对 principals / 有效期 / key id。
- 吊销后用 `ssh-keygen -Q -f <KRL> <公钥或证书>` 验证是否命中吊销列表。
- 服务器侧建议同时核对 `sshd -T | grep -iE 'trustedusercakeys|revokedkeys|authorizedprincipalsfile'`。

## 未来 TODO

- [ ] 独立“同步 KRL 到服务器”菜单项（当前吊销后需手动分发，或重新执行“部署 CA 公钥到目标服务器”顺带分发 KRL）
- [ ] host certificate 支持（`ssh-keygen -h`，用于主机证书与 `@cert-authority` 信任模型） 
