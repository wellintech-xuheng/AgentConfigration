# Windows + Docker Desktop 商业版部署指南

## 支持范围

本版本只支持 Windows 10/11 上的 Docker Desktop（Linux 容器）。它保持 Dify Community 运行模式，但增加
独立的离线商业授权边界。每台已授权机器只允许创建一个工作区。当前尚无 Windows Server + Docker Desktop
的真实验收证据；Windows Server 不在当前承诺范围内，现场遇到此环境时应停止并另行确认容器运行方案。

授权分为永久授权和期限授权。期限授权到期后固定宽限 7 天；宽限结束、机器码变化、授权被修改、可信时间
明显回拨或授权状态损坏时，业务入口会锁定，但不会删除 Dify 数据。

## 发布包不包含的内容

- 生产签发私钥和签发程序；
- 客户授权文件、设备私钥或证书；
- `.env`、数据库、Docker volume、知识库、向量数据、账号和历史会话；
- Marketplace、模板市场或 GitHub 在线插件安装能力。

`examples/dsl` 只包含已脱敏的可选 DSL 示例。新部署不会自动导入这些示例。

## 首次安装

前置条件：Docker Desktop 已切换为 Linux 容器，Windows 已安装 PowerShell 7.4 或更高版本，并使用管理员
权限启动 `pwsh`。Windows 自带的 PowerShell 5.1 不在支持范围内，脚本会在修改系统前拒绝运行。客户电脑
不需要安装 .NET SDK，Windows Agent 已包含在正式发布 ZIP 中。

1. 使用软件供应方通过正式发布流程生成并提供或上传到 GitHub Releases 的完整发布 ZIP。普通
   `git clone`、GitHub “Download ZIP”以及自动生成的“Source code”压缩包不包含预编译的自包含 Windows
   Agent，不能作为客户安装包。预编译 Agent 的实际大小和 SHA-256 以发布包内
   `payload/windows-agent/manifest.json` 为准。

   解压前自动校验同名 `.zip.sha256`。把示例文件名改为实际发布文件名：

   ```powershell
   $zipPath = (Resolve-Path -LiteralPath '.\dify-commercial-online-2026.09.01.zip').Path
   $checksumPath = $zipPath + '.sha256'
   $expectedHash = ((Get-Content -LiteralPath $checksumPath -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
   $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
   if ($expectedHash -notmatch '^[0-9a-f]{64}$' -or $actualHash -cne $expectedHash) {
     throw '发布 ZIP 的 SHA-256 校验失败，停止部署。'
   }
   ```

   只有脚本没有报错时才能完整解压并进入发布包根目录。
2. 启动 Docker Desktop，确认 `docker version` 的 Server 部分可用。
3. 在管理员 `pwsh` 中安装 Windows 授权代理：

   ```powershell
   pwsh -File .\commercial-license\scripts\Install-WindowsAgent.ps1
   ```

   安装器会生成本机设备密钥、本地 mTLS CA、Agent 服务证书和 Gateway 客户端证书；设备私钥受
   DPAPI LocalMachine 保护。安装器不会覆盖已有状态，以免静默改变机器身份。

4. 导出授权申请文件：

   ```powershell
   pwsh -File .\commercial-license\scripts\Get-MachineCode.ps1 -OutputPath .\license-request.json
   ```

   把 `license-request.json` 交给授权提供方。它包含申请版本、产品标识、机器码和设备公钥，不包含私钥。

5. 生成本地配置和随机内部密钥（不会覆盖已有配置，也不要提交生成的文件）：

   ```powershell
   pwsh -File .\commercial-license\scripts\Prepare-CommercialDeployment.ps1
   ```

   如需设置固定的首次管理员密码，可随后只在本机编辑 `docker/.env` 的 `INIT_PASSWORD`。

6. 构建并启动：

   ```powershell
   docker compose -p dify-commercial -f .\docker\docker-compose.yaml up -d --build
   ```

7. 浏览器访问部署地址。未授权时只显示授权页、机器信息和上传入口。选择授权提供方返回的 JSON 授权文件
   并上传；验证成功后刷新页面。

## 日常操作

`docker compose down` 不会删除具名卷；不要添加 `-v`。Windows Agent 的机器身份和授权可信状态位于
`%ProgramData%\DifyCommercialLicense`，不在 Docker 卷内。不要删除、复制或手工修改该目录。

升级代码前先备份 Docker 数据卷和 `%ProgramData%\DifyCommercialLicense`。恢复必须回到同一台 Windows
机器；把授权文件或 Docker 卷复制到另一台机器不会获得授权。

### 已安装客户升级

已安装客户必须在原部署仓库目录中升级，不要再次运行 `Install-WindowsAgent.ps1`，也不要删除或替换
`%ProgramData%\DifyCommercialLicense`。当发行方更换授权签发密钥时，先用现有安装生成授权申请文件，
取得绑定同一机器码和设备公钥的新授权文件，再在管理员 `pwsh` 中执行：

升级前先取得新的正式发布 ZIP 及同名 `.zip.sha256`，使用首次安装中的命令验证哈希，并备份原部署目录的
`docker\.env`、`docker\envs\commercial-license.env`、`docker\volumes` 和
`%ProgramData%\DifyCommercialLicense`。**不要先删除、重命名或整体替换原部署目录。** 将新发布 ZIP 的
内容覆盖合并到原部署目录；发布 ZIP 不包含现场 `.env`、运行数据和证书，覆盖合并时必须确认这些原有文件和
目录仍然保留。随后从原部署目录运行升级命令，使工具同时使用新发布包的
`payload\windows-agent`、原部署配置和原 Docker 数据。

```powershell
pwsh -File .\commercial-license\scripts\Get-MachineCode.ps1 -OutputPath .\license-request.json
pwsh -File .\commercial-license\scripts\Upgrade-WindowsAgent.ps1 `
  -LicensePath C:\licenses\customer.license.json `
  -PublicBaseUri http://127.0.0.1:8099 `
  -ComposeProject dify-commercial
```

将 `PublicBaseUri` 改为当前部署实际访问地址。升级工具先用新 Agent 对授权文件、当前机器码、当前设备公钥
和有效期做只读预检；预检通过后才原子替换 Windows Agent，并只重建
`commercial_license_gateway`。工具会验证 Windows 服务实际拥有 TCP 19443、Gateway 健康，以及升级前后
机器码和设备公钥完全一致。它不会写入授权文件，也不会改变设备身份、激活记录、可信时间或 Docker 业务数据。

第一阶段完成后系统会按设计保持锁定，控制台会打印本次事务目录。可以先在 `/license` 页面上传刚才
预检通过的新授权文件，再运行完成脚本；也可以直接让完成脚本上传：

```powershell
pwsh -File .\commercial-license\scripts\Finalize-WindowsAgentUpgrade.ps1 `
  -TransactionDirectory "C:\ProgramData\DifyCommercialLicenseUpgradeBackups\控制台打印的目录" `
  -LicensePath C:\licenses\customer.license.json `
  -PublicBaseUri http://127.0.0.1:8099 `
  -ComposeProject dify-commercial
```

`PublicBaseUri` 在完成阶段只允许本机回环地址，而且不会作为提交证据。完成脚本会校验 Windows 服务绑定、
候选 Agent 哈希、Compose project/service 标签及候选 Gateway 镜像 ID，然后从已验证的本机 `api` 容器向同一
Gateway 服务完成授权上传、状态读取及内部鉴权。只有授权状态为 `valid`、签名授权 ID 与预检一致并获得 204
空响应后，整次升级才会标记为 `Committed`。第一阶段失败会恢复旧 Agent、旧 Gateway 镜像和原授权可用性；恢复材料、
镜像归档及带哈希的事务清单位于 `%ProgramData%\DifyCommercialLicenseUpgradeBackups`。检测到未完成事务时
会拒绝开启第二次升级，避免覆盖恢复证据。真实 Windows + Docker Desktop 的断电、Docker 构建失败和服务
启动失败注入仍应在正式发版前验收。

如果断电或主机异常重启后，事务停在 `Prepared`、`AgentReplacing`、`AgentReplaced`、`GatewayReplacing`、
`GatewayReplaced` 或可重试的 `RecoveryInProgress`，不要手工替换程序、镜像或授权文件。使用控制台曾打印
的事务目录执行：

```powershell
pwsh -File .\commercial-license\scripts\Recover-WindowsAgentUpgrade.ps1 `
  -TransactionDirectory "C:\ProgramData\DifyCommercialLicenseUpgradeBackups\本次事务目录" `
  -PublicBaseUri http://127.0.0.1:8099 `
  -ComposeProject dify-commercial
```

恢复工具只在受保护授权文件仍与升级前记录的 SHA-256 完全一致时回滚旧组件，并校验旧 Agent、候选 Agent、
Gateway 镜像归档及旧镜像 ID。恢复后必须同时通过端口归属、Gateway 健康、机器身份、原授权状态和 API 容器
内部鉴权探针，事务才写为 `RolledBack`。如果授权文件缺失、不可读、哈希变化，或者实时状态表明预检的新
授权已处于 `valid`、`grace` 或 `expired`，工具不会回滚组件，而是写入 `ForwardRepairRequired`，此时应修复
当前版本并重新运行完成脚本。恢复工具不会写入授权文件。
即使异常中断后的 Gateway 容器缺失或无法健康启动，只要受保护授权哈希和本地 Agent 身份仍能证明未跨越
授权提交边界，恢复工具也可直接使用已校验的离线 Gateway 镜像归档继续重建和验收。

永久授权本身没有到期日，但本机 Agent 与 Docker Gateway 的 mTLS 传输证书有效期为 10 年。应在证书
到期前用管理员 `pwsh` 执行以下命令；它只轮换传输证书，不改变机器码、设备密钥、授权文件、可信
时间或 Dify 数据，因此永久授权不需要重新申请：

```powershell
pwsh -File .\commercial-license\scripts\Renew-WindowsAgentMtls.ps1
```

若 Compose 项目名或 Web 端口不是默认值，使用 `-ComposeProject` 和 `-LicenseMachineUri` 显式指定。工具
会先备份旧证书，重启 Windows Agent 和授权 Gateway，并通过 `/license/machine` 验证真实 mTLS 路径；
失败时自动回滚旧证书并保留恢复备份。

## 离线功能边界

前端会隐藏并拦截 Marketplace、模板市场、GitHub 插件安装、在线插件更新和外部帮助入口。仍保留：

- 已安装插件管理；
- 本地 `.difypkg` 上传；
- Chatflow、Workflow、知识库和本地模型配置；
- 脱敏 DSL 的手动导入。

这是一套普通商业防护，不承诺抵抗拥有 Windows 管理员权限、能够修改源码并重新构建全部组件的攻击者。

## 故障定位

- 授权页显示 Agent 不可用：检查 Windows 服务 `DifyCommercialLicenseAgent`、TCP 19443 监听和 Docker
  Desktop/WSL 防火墙范围。
- 上传返回 `binding_mismatch`：授权文件不是为本机当前机器码和设备公钥签发。
- 状态为 `clock_rollback`：系统时间或受保护可信时间状态出现回退/损坏，不能通过重新上传授权绕过。
- Docker 容器启动但业务返回锁定：先访问 `/license/status`，不要删除数据库或授权状态。

## 安全与法律说明

仓库根目录的 Dify 原始许可证和版权声明继续适用。新增授权组件的第三方依赖见
`commercial-license/THIRD-PARTY-NOTICES.md`。正式商业发布前仍需由发行方完成法律身份、商用条款、SBOM
和第三方许可证复核。
