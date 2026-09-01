# Windows + Docker Desktop 一键安装方案（已批准，待实施）

## 1. 文档状态

- 状态：方案已批准，尚未实施。
- 批准日期：2026-08-30。
- 目标平台：Windows + Docker Desktop（Linux 容器）。
- 当前决策：客户明日部署仍使用现有手动安装流程；只有在用户明确通知“开始开发”后，才实施本方案。
- 本轮边界：只固化计划，不修改安装、授权或运行代码，不构建发布包，不提交或推送仓库。

## 2. 目标

客户拿到发布目录后双击 `Setup.cmd`，在黑框引导下完成必要输入，安装程序自动完成环境检查、Windows 授权 Agent 安装、机器码申请文件生成、Dify 商业版配置、Docker 镜像获取与服务启动，最后打开授权文件上传页面。

目标用户流程：

```text
双击 Setup.cmd
→ 检查管理员权限和 Docker Desktop
→ 选择局域网 IPv4 地址
→ 确认 HTTP 端口
→ 安装并验证 Windows Agent
→ 生成 license-request.json
→ 配置并启动 Docker 服务
→ 打开 http://<局域网IP>:<HTTP端口>/license
→ 用户上传已签发的授权文件
```

第一版是“联网部署、离线授权”：Docker 镜像允许联网拉取或在本机构建，不要求形成完全离线镜像包。

## 3. 已批准的技术方案

### 3.1 安装入口

- `Setup.cmd` 仅作为薄入口：定位自身目录、请求管理员权限、启动随包携带的 `pwsh.exe`。
- Windows PowerShell 5.1 只允许作为可选启动或提权入口，不执行授权、证书、密钥、状态机等核心逻辑。
- 核心安装逻辑由便携 PowerShell 7.6 LTS 执行。
- 发布时必须锁定并记录一个经过验证的精确补丁版本；初始计划版本为 `7.6.5`，实施前须验证其官方归档、系统兼容性和 SHA-256，验证通过后写入包清单。禁止使用动态“latest”下载地址。

### 3.2 随包运行时与 Agent

发布目录包含：

```text
AgentConfiguration/
├─ Setup.cmd
├─ runtime/
│  └─ pwsh/
│     └─ pwsh.exe
├─ setup/
│  ├─ Setup.ps1
│  └─ modules/
├─ payload/
│  ├─ windows-agent/
│  │  └─ CommercialLicense.WindowsAgent.Host.exe
│  └─ manifest.json
├─ commercial-license/
└─ docker/
```

- Windows Agent 使用 .NET 8 `win-x64` self-contained 预编译发布物。
- 客户电脑不需要安装 .NET SDK 或 .NET Runtime。
- `manifest.json` 固定 PowerShell、Agent、脚本及关键载荷的版本和 SHA-256。
- `manifest.json` 本身必须使用发行方代码签名密钥签名，并由 Setup 内嵌的独立公钥验签；也可在实施设计中
  选择等价的 Authenticode 完整链路，但不能把“清单和载荷一起替换后仍匹配”误当成防篡改能力。
- 对系统进行任何持久化修改前，Setup 必须先验证清单真实性，再完成文件哈希校验。SHA-256 用于载荷完整性，
  已认证清单或可信代码签名用于来源真实性。

### 3.3 Docker 与数据组件

- Setup 不安装 Docker Desktop；客户必须提前安装并启动 Docker Desktop，且切换到 Linux 容器。
- Setup 检查 Docker Server 实际可用性及 Docker Compose v2，不以客户端命令存在作为通过依据。
- 第一版固定使用 Docker Compose 内置的 PostgreSQL、Redis 和 Weaviate。
- 第一版不复用客户宿主机已有的 SQL Server、PostgreSQL 或 Redis，不提供外部数据库接入选项。
- 内置 PostgreSQL、Redis、Weaviate 只在 Compose 内部网络通信，不映射宿主机默认端口，因此不会与宿主机已有 SQL Server、PostgreSQL、Redis 产生端口冲突。
- V1 允许从网络拉取 Docker 镜像或执行必要的本机构建；完全离线镜像交付不属于本阶段。

### 3.4 最小交互输入

只保留两项必要交互：

1. 局域网 IPv4 地址
   - Setup 自动枚举有效网卡和 IPv4 地址并提供编号选择。
   - 用户可以手工输入地址，但必须验证该地址确实属于本机活动网卡。
   - 服务监听不绑定到单一 IP；所选 IP 用于生成公共访问地址和最终访问链接。

2. HTTP 端口
   - 默认尝试端口 `80`。
   - 若端口被占用，显示占用进程或服务信息，推荐改用 `8099`。
   - 用户可以输入其他端口；Setup 必须重新验证端口范围和占用情况。

其余决定：

- 第一版默认 HTTP-only，不自动配置 HTTPS/443。
- 实施时必须同步修改 Compose 端口发布：HTTP-only 模式不得发布或占用宿主机 443；验收需实际证明 443
  未被本部署监听，而不只是把 `NGINX_HTTPS_ENABLED` 设为 `false`。
- Windows Agent 端口 `19443` 固定，不允许用户修改。
- 如果 `19443` 已由正确安装且身份一致的 Agent 占用，Setup 验证后复用；如果由其他进程占用，Setup 明确失败并停止，不自动改端口或杀进程。
- 数据库、Redis、Weaviate、Agent 内部端口不向用户提问。
- 平台管理员账号和密码仍由用户在网页首次初始化时创建，不在黑框中收集。

## 4. 耐久状态机与断点续装

### 4.1 状态存储

安装状态单独保存在：

```text
%ProgramData%\DifyCommercialSetup\<deployment-id>\state.json
```

`deployment-id` 必须稳定、可发现且可重复推导。V1 在首次运行时生成随机 UUID，并在
`%ProgramData%\DifyCommercialSetup\installations.json` 中以规范化仓库根路径和产品 ID 建立原子索引；后续从
相同部署目录启动时必须复用原 ID。目录移动时不得静默创建第二个部署，应显示原路径并要求显式恢复/迁移。
索引损坏时只能通过已签名状态和现有部署身份进行恢复，不能生成新 ID 后从头安装。

授权身份继续保存在：

```text
%ProgramData%\DifyCommercialLicense
```

两者不得混用。重新运行 Setup 不得重新生成已有设备身份。

### 4.2 阶段划分

```text
PackageVerified
→ DockerReady
→ ConfigurationCaptured
→ AgentInstalled
→ MachineRequestExported
→ DeploymentConfigured
→ ImagesReady
→ ComposeStarted
→ LicenseRouteVerified
→ ReadyForLicense
```

每个阶段必须：

1. 原子记录即将执行的阶段和输入摘要；
2. 执行动作；
3. 使用文件哈希、进程、端口、服务、Docker 或 HTTP 真实探针验证结果；
4. 原子记录完成状态、时间、版本和可审核证据；
5. 仅在验证通过后进入下一阶段。

### 4.3 恢复规则

- 每次启动都读取状态文件，但不能仅信任状态文件。
- Setup 从头快速复验已完成阶段，从第一个不满足的阶段继续。
- 中断发生在写入或替换过程中时，应保留临时文件和诊断信息，并使用原子替换避免半写 JSON。
- 已存在数据或授权身份时，默认保留并复用。
- Setup 不执行 `docker compose down -v`，不删除数据库卷，不删除授权身份，不通过重装 Agent 处理普通错误。
- 不确定外部状态时停止并给出明确恢复指引，不猜测成功。
- 同一时间只允许一个 Setup、升级、证书续期或授权维护事务运行，复用全局维护互斥机制。

## 5. 安全边界

- 核心逻辑只能由随包的固定 PowerShell 7.6 LTS 运行时执行。
- 包清单及所有关键文件在使用前校验 SHA-256；哈希不符立即停止。
- Agent 使用已嵌入生产公钥锚点的预编译自包含发布物。
- 私钥、签发工具、签发密钥备份和其他客户的授权文件绝不进入客户发布包。
- Setup 不接受修改机器码、设备公钥或授权 JSON 的操作。
- 管理员提权后的实际脚本路径必须为清单内的规范路径，拒绝重解析点、路径穿越及不可信替换。
- 状态目录和授权目录使用受限 ACL；日志不得输出秘密、证书私钥或完整敏感配置。
- 网络下载必须固定来源、版本和哈希；不得执行未固定版本的远程脚本。
- 防火墙变更必须精确限定为所选 HTTP 端口，并在执行前明确显示；不开放数据库、Redis、Weaviate 或 Agent 端口给局域网。

## 6. 真实完成条件

Setup 只有在以下条件全部由当前运行证据证明后，才能显示“已准备上传授权”：

- Docker Desktop Server 可用并运行 Linux 容器；
- Docker Compose v2 可用；
- Windows Agent 服务状态正常；
- Agent 进程真实拥有 `19443` 监听；
- Agent `/health/live` 返回成功；
- `/license/machine` 与导出的 `license-request.json` 身份一致；
- 所需 Compose 服务均达到预期运行或健康状态；
- `http://<所选IP>:<端口>/license` 从本机通过所选局域网地址可访问；
- 授权页面可加载；
- `license-request.json` 的最终路径明确显示给用户；
- 默认浏览器成功发起打开授权上传地址，或明确输出可复制链接。

授权文件的签发和上传仍沿用当前实现：客户将机器码申请 JSON 发给授权方，授权方使用独立的私有签发工具生成 `.license.json`，客户在网页授权页选择并上传。

## 7. 测试与验收计划

开发时遵循“失败复现/测试 → 实现 → 最小测试 → 回归和真实验收”。至少覆盖：

### 7.1 自动化测试

- `Setup.cmd` 只调用随包 `pwsh.exe`，PowerShell 5.1 不进入核心逻辑。
- 固定版本及清单哈希校验成功和失败路径。
- IP 枚举、无有效网卡、手工输入非本机 IP。
- 80 空闲、80 被占用、8099 被占用、非法端口输入。
- 19443 为正确 Agent、其他进程占用、Agent 身份不一致。
- Docker 未安装、Docker Desktop 未启动、Windows 容器模式、Compose 不可用。
- 各状态阶段中断后重入，重复执行保持幂等。
- 损坏、截断或被篡改的状态文件。
- 现有授权身份、Docker 数据卷和配置不会被重新生成或删除。
- 镜像拉取失败、构建失败、Compose 部分启动、健康检查超时。
- 防火墙规则精确性及重复执行。
- 中文路径、空格路径、非 ASCII 用户名和 UTF-8 日志。

### 7.2 真实 Windows 验收

- 干净 Windows 10/11 + Docker Desktop 首次安装。
- Windows Server 支持范围须在实施前明确并单独验证。
- 已安装 SQL Server、PostgreSQL、Redis 的主机，证明无宿主端口冲突。
- 多网卡、VPN、虚拟网卡环境下的 IPv4 选择。
- 每个持久化阶段人工终止进程或重启电脑后的断点续装。
- Docker Desktop 重启、网络中断和镜像拉取中断后的恢复。
- 从局域网另一台电脑访问所输出链接。
- 上传正确授权、错误机器授权、篡改授权和过期授权。
- 全流程不得依赖客户安装 .NET SDK 或系统 PowerShell 7。

编译通过、单元测试通过或容器启动均不能单独等同于端到端完成；最终结论必须以真实 Windows + Docker Desktop 全流程证据为准。

## 8. 预估工作量

V1（联网获取镜像，不包含完整离线镜像包）：

- 设计细化、状态机和失败测试：1～2.5 人日；
- 便携 PowerShell、预编译 Agent 和 manifest：2～3 人日；
- 现有 Agent 安装与配置脚本幂等化：3～5 人日；
- Setup 交互和断点续装：4～6 人日；
- IP、端口、防火墙和公共 URL：2～3 人日；
- Docker 启动与真实健康检查：2～3 人日；
- 自动化测试、真实 Windows 故障注入和文档：4～6 人日。

合计：约 16～26 人日。单人串行约 3～5 周；合理并行约 2～3 周。

后续完全离线部署包（镜像归档、版本锁定、空间检查、导入恢复、介质校验和升级策略）预计另需 5～10 人日，须单独设计和验收。

## 9. 不在 V1 范围内

- 自动下载或安装 Docker Desktop；
- 复用客户已有 SQL Server、PostgreSQL 或 Redis；
- 外部数据库迁移；
- 默认 HTTPS、自动证书申请或企业 PKI 集成；
- 完整离线 Docker 镜像包；
- 静默无人值守批量部署；
- 自动签发授权；
- 更改现有严格机器绑定、永久/期限授权、7 天宽限期或单工作区授权规则。

## 10. 开发启动门槛

当前仅保存方案。客户明日部署使用现有手动安装方式和现有授权流程。

在用户完成客户部署并明确通知“开始开发一键安装版”之前：

- 不创建 `Setup.cmd`；
- 不下载或加入 PowerShell 便携运行时；
- 不生成新的 Agent 发布物；
- 不修改现有安装脚本、Compose 或授权逻辑；
- 不提交或推送与本方案实施有关的变更。

正式开始时，应先重新核验仓库 Git 状态、当前进度文件、运行身份、现有安装脚本和 PowerShell 精确版本可用性，再建立失败测试并分阶段实施。
