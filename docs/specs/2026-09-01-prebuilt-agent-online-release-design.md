# 预编译 Windows Agent 在线部署版设计

## 1. 状态与目标

- 状态：用户已于 2026-09-01 确认实施。
- 目标：修复多台真实 Windows 电脑均无法从源码完成部署的系统性发布缺陷，形成可重复的正式在线部署包。
- 核心边界：客户不再还原或编译 Windows Agent；Docker 镜像仍可在线拉取，API、Web、Gateway 仍可按发布包中的固定 Dockerfile 构建。
- 非目标：本阶段不制作数 GB 的离线 Docker 镜像归档，不实现完整 `Setup.cmd` 一键安装状态机。

## 2. 已确认根因

旧安装流程在客户源码目录执行：

```text
dotnet restore --locked-mode -r win-x64
dotnet publish -r win-x64 --self-contained
```

Core 和 WindowsAgent 的锁文件最初没有 `win-x64` RID 区段，Windows 安装报 NU1004。现场使用
`--force-evaluate` 后，共享的 Core 锁文件被改为包含 `win-x64`，随后无 RID 的 Linux Gateway Docker 构建
读取同一文件并反向报 NU1004。因此，客户现场 Windows 构建和 Linux 容器构建不能共享可变锁文件状态。

## 3. 发布包结构

```text
AgentConfiguration/
├─ payload/
│  └─ windows-agent/
│     ├─ CommercialLicense.WindowsAgent.Host.exe
│     └─ manifest.json
├─ commercial-license/
├─ docker/
├─ api/
├─ web/
└─ ...其余 Docker 构建所需的受控源码
```

预编译二进制不直接提交到普通 Git 历史；发行构建器在受控构建机生成发布目录和压缩包。公开源码仓库保存构建
脚本、安装脚本和测试，发布包通过独立发布附件、受控文件渠道或后续制品库交付。

## 4. Payload 固定契约

`payload/windows-agent/manifest.json` 必须是 UTF-8 无 BOM 的严格 JSON，并包含：

```json
{
  "schemaVersion": 1,
  "product": "dify-commercial-windows-agent",
  "runtime": "win-x64",
  "entryPoint": "CommercialLicense.WindowsAgent.Host.exe",
  "files": [
    {
      "path": "CommercialLicense.WindowsAgent.Host.exe",
      "size": 0,
      "sha256": "64位小写十六进制"
    }
  ]
}
```

实际 `size` 必须等于二进制字节数。安装器拒绝未知顶层字段、未知文件字段、重复路径、绝对路径、目录穿越、
额外文件、大小不符、哈希不符、错误产品、错误 RID 和错误入口文件。

SHA-256 在本阶段用于发现损坏或不完整交付；它不替代后续一键安装版计划中的签名清单或 Authenticode 来源认证。

## 5. 发行构建流程

发行方运行 `commercial-license/scripts/Build-WindowsAgentPayload.ps1`：

1. 校验 PowerShell、.NET SDK、源项目和输出路径；
2. 记录三个 `packages.lock.json` 的原始 SHA-256；
3. 把商业授权源码和构建属性复制到独立临时目录；
4. 仅在临时目录执行 `win-x64 --force-evaluate` 和 self-contained 单文件发布；
5. 检查输出为非空 Windows PE 文件；
6. 生成固定 manifest；
7. 原子写入目标发布根的 `payload/windows-agent`；
8. 再次验证源仓库三个锁文件 SHA-256 完全不变；
9. 失败时不留下半成品 payload。

只有发行构建机需要 .NET SDK 和 NuGet 网络访问。

完整交付包由 `commercial-license/scripts/Build-OnlineRelease.ps1` 生成。正式模式要求 Git 工作树干净，使用
`git archive HEAD` 冻结源码快照，并从该快照内的构建脚本和源码生成 Agent payload，避免构建期间的工作树
变化导致源码、提交号和二进制来源不一致。输出目录必须位于仓库外，生成发布目录、ZIP、
`release-manifest.json` 和同名 `.zip.sha256`。`-AllowDirty` 只用于开发契约测试，不得用于客户发行。

## 6. 客户安装流程

`Install-WindowsAgent.ps1` 在管理员 PowerShell 7.4+ 中运行，但不得调用 `dotnet`：

1. 在任何服务、证书、ACL、防火墙、安装目录或状态目录变更前，完整验证 manifest 和 payload；
2. 把已验证的 Agent 复制到原有受限安装目录；
3. 延续现有设备身份、DPAPI、mTLS、服务、防火墙、失败回滚和监听所有权逻辑；
4. 首次安装成功后继续生成机器码、创建 Docker 配置并运行 Compose；
5. 安装前后仓库源码及所有锁文件必须字节级不变。

客户电脑不再要求 .NET SDK 或 .NET Runtime；预编译 Agent 是 .NET 8 `win-x64` self-contained 单文件。

## 7. 升级一致性

已经发布的 `Upgrade-WindowsAgent.ps1` 同样不得继续从客户源码编译候选 Agent。它必须复用相同 payload 和
manifest 验证契约，把已验证候选放入既有两阶段升级、回滚、身份验证和新授权预检流程。初装与升级不能采用
两套不同的候选来源安全规则。

## 8. 自动化验收

至少包含：

- 静态证明 Install/Upgrade 脚本不包含 `dotnet restore` 或 `dotnet publish`；
- 缺失 manifest、错误 schema、未知字段、遍历路径、额外文件、长度错误和哈希错误均在任何持久化变更前失败；
- payload 构建前后三个锁文件哈希不变；
- payload 生成后能够再次通过 manifest 校验；
- 干净源码先构建 payload、再构建 Gateway；反向顺序也通过；
- 安装脚本运行前后 Git 工作树保持干净；
- 客户环境没有 .NET SDK 时仍能安装 Agent；
- Gateway Linux Docker 构建不再出现跨平台 RID NU1004；
- 现有授权核心、Gateway、升级恢复、Compose 和前端离线能力回归测试继续通过。

## 9. 发布验收

只有以下证据全部存在，才能称为“可部署版本”：

1. 发行构建器生成完整 payload 和校验清单；
2. 自动化测试及三个生产镜像构建通过；
3. 本机从全新发布目录完成 Agent 安装、Gateway 构建、Compose 启动和授权页探针；
4. 至少两台干净 Windows 10/11 + Docker Desktop 电脑从同一发布包完成端到端部署；
5. 两台电脑均无需安装 .NET SDK，且安装后源文件和锁文件无变化；
6. 失败项、未执行项和网络依赖被明确记录，不能用单独编译成功替代端到端结论。

## 10. 回滚

- 在新版本通过双机验收前，旧提交不得重新标记为可部署版本。
- 安装器在 manifest 验证失败时不进行任何系统修改。
- 已有安装升级继续使用现有两阶段事务和离线 Gateway 回滚镜像；候选 Agent 只改变来源，不改变机器身份、
  授权状态、可信时间或数据库数据。
