# Windows + Docker Desktop 商业版部署指南

## 支持范围

本版本只支持 Windows 10/11 或 Windows Server 上的 Docker Desktop（Linux 容器）。它保持 Dify Community
运行模式，但增加独立的离线商业授权边界。每台已授权机器只允许创建一个工作区。

授权分为永久授权和期限授权。期限授权到期后固定宽限 7 天；宽限结束、机器码变化、授权被修改、可信时间
明显回拨或授权状态损坏时，业务入口会锁定，但不会删除 Dify 数据。

## 发布包不包含的内容

- 生产签发私钥和签发程序；
- 客户授权文件、设备私钥或证书；
- `.env`、数据库、Docker volume、知识库、向量数据、账号和历史会话；
- Marketplace、模板市场或 GitHub 在线插件安装能力。

`examples/dsl` 只包含已脱敏的可选 DSL 示例。新部署不会自动导入这些示例。

## 首次安装

前置条件：Docker Desktop 已切换为 Linux 容器，Windows 已安装 .NET 8 SDK 与 PowerShell 7.4 或更高版本，
并使用管理员权限启动 `pwsh`。Windows 自带的 PowerShell 5.1 不在支持范围内，脚本会在修改系统前拒绝运行。

1. 克隆仓库后进入仓库根目录。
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

   把 `license-request.json` 交给授权提供方。它只包含机器码和设备公钥，不包含私钥。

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
