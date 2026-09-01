# Agent Configuration 智能体低代码组态平台

Agent Configuration 是面向企业私有化部署的智能体应用开发平台。平台通过可视化画布和低代码组态方式，帮助用户快速创建工作流、对话流、Agent 和知识库应用，并可连接 TDengine IDMP 模型及企业现有业务系统。

本版本面向 Windows + Docker Desktop 部署，采用严格机器绑定的离线授权机制。未取得有效授权时，系统仅开放授权页面，不开放业务功能。

## 核心能力

### 低代码智能应用组态

- **Workflow 工作流**：通过可视化节点编排模型、代码、条件分支、变量、工具和外部接口，适合自动化任务和业务流程。
- **Chatflow 对话流**：构建支持上下文、多轮问答、知识检索、问题分类和流式输出的对话应用。
- **Agent 智能体**：使用 Function Calling 或 ReAct 等方式，让模型根据任务自主选择并调用工具。
- **知识库与 RAG**：导入企业文档，完成分段、索引、向量检索、召回和基于知识的问答。
- **DSL 导入导出**：应用可以导出为 DSL 文件，便于备份、迁移、复用和版本管理。

### TDengine IDMP 模型支持

平台支持通过本地 `tdengine_idmp` 模型插件接入 TDengine IDMP 智能问答能力，可在 Chatflow、Workflow 或 Agent 中作为模型节点使用：

- 支持 IDMP 智能问答模型；
- 支持流式返回回答；
- 支持在同一个应用会话中持续复用 IDMP 会话上下文；
- 支持将 IDMP 作为复杂应用中的一个分支，与知识库、其他模型和业务规则组合；
- 提供脱敏 DSL 示例，参见 [`examples/dsl`](./examples/dsl/README.md)。

IDMP 插件包、IDMP API Key、服务地址和生产凭据由部署方另行提供，不包含在本公开源码仓库中。

### 第三方系统便捷集成

平台提供多种集成方式，可将已有业务系统、数据服务和自动化工具接入智能应用：

- 使用 OpenAPI/Swagger 定义创建自定义工具；
- 使用 HTTP 请求节点调用 REST API；
- 使用 Webhook 和触发器接收第三方事件；
- 使用本地插件包扩展模型、工具、数据源和触发器；
- 通过应用 API 将已发布的 Workflow、Chatflow 或 Agent 嵌入现有产品；
- 通过变量、代码节点、模板节点和条件分支完成数据转换与业务编排。

公开部署默认关闭 Marketplace、模板市场、GitHub 在线插件安装和在线更新。经审核的插件应使用本地 `.difypkg` 文件安装。

## 获取授权

### 授权类型

平台支持两种授权：

- **永久授权**：授权本身没有到期日；
- **期限授权**：在授权有效期内使用，到期后提供固定 7 天宽限期，宽限期结束后锁定业务入口。

每份授权与当前 Windows 机器的机器码和设备公钥严格绑定。机器码变化，或者将授权文件、Docker 数据卷复制到另一台电脑，都不能使另一台电脑获得授权。系统同时提供基础时间回拨检测，授权文件被修改或可信授权状态损坏时将拒绝运行。

每台授权机器仅允许创建一个工作区。

### 授权申请流程

授权签发私钥不包含在本仓库中，本公开仓库也不提供在线自助签发。请通过软件供应方、购买渠道或项目负责人申请授权。

1. 准备以下环境：

   - Windows 10/11；
   - Docker Desktop，并切换为 Linux 容器；
   - PowerShell 7.4 或更高版本。

   客户电脑不需要安装 .NET SDK 或 .NET Runtime。当前版本尚无 Windows Server + Docker Desktop 的真实验收
   证据；Windows Server 不在当前承诺范围内，现场遇到此环境时应停止并另行确认容器运行方案。

2. 客户必须使用软件供应方通过正式发布流程生成并提供或上传到 GitHub Releases 的发布 ZIP。普通
   `git clone`、GitHub “Download ZIP”以及自动生成的“Source code”压缩包不包含预编译的自包含 Windows
   Agent，不能作为安装包。预编译 Agent 的实际大小和 SHA-256 以发布包内
   `payload/windows-agent/manifest.json` 为准。核对同名 `.zip.sha256` 后完整解压，再使用管理员权限打开
   `pwsh`，在发布包根目录安装授权代理：

   ```powershell
   pwsh -File .\commercial-license\scripts\Install-WindowsAgent.ps1
   ```

3. 保持当前“管理员权限”的 `pwsh` 窗口不变，生成本机授权申请文件。授权代理的设备身份只允许
   LocalSystem 和本机管理员读取，因此不要切换到普通权限终端：

   ```powershell
   pwsh -File .\commercial-license\scripts\Get-MachineCode.ps1 -OutputPath .\license-request.json
   ```

4. 将生成的 `license-request.json` 交给授权提供方，并说明需要永久授权还是期限授权。申请文件包含申请
   版本、产品标识、机器码和设备公钥，不包含设备私钥。

5. 授权提供方返回签名后的 JSON 授权文件。启动平台后打开 `/license`，选择该文件并上传。

6. 授权校验成功后刷新页面，即可进入平台并创建唯一工作区。

> 不要修改授权申请文件或授权文件。授权文件只能在生成该申请文件的原 Windows 机器上使用。

## 快速部署

获取授权申请文件后，继续生成本机部署配置：

```powershell
pwsh -File .\commercial-license\scripts\Prepare-CommercialDeployment.ps1
```

如需设置固定的首次管理员密码，可在本机编辑 `docker/.env` 中的 `INIT_PASSWORD`。不要将生成的 `.env`、授权文件或任何私钥提交到 Git。

构建并启动全部服务：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml up -d --build
```

浏览器访问部署地址。首次访问时按照授权页面提示上传授权文件，然后完成工作区初始化。

完整安装、证书续期、升级和故障排查请阅读：[Windows + Docker Desktop 部署指南](./docs/commercial/WINDOWS-DOCKER-DEPLOYMENT.md)。

已经安装过授权代理的客户升级时不要重新运行首次安装脚本。请在原部署目录中使用
`commercial-license/scripts/Upgrade-WindowsAgent.ps1`，再使用
`commercial-license/scripts/Finalize-WindowsAgentUpgrade.ps1` 完成授权提交。第一阶段保留原机器身份并可
回滚，第二阶段只有在新授权有效且内部业务授权探针通过后才标记完成。

## 数据安全与日常运维

- `docker compose down` 不会删除具名数据卷；不要附加 `-v`。
- 升级前应备份 Docker 数据卷和 `%ProgramData%\DifyCommercialLicense`。
- 不要删除、复制或手工修改 `%ProgramData%\DifyCommercialLicense`。
- 授权锁定不会主动删除工作流、对话流、知识库或其他业务数据。
- 源码仓库不包含客户授权、生产签发私钥、数据库、知识库、向量数据、账号或历史会话。

## 示例应用

[`examples/dsl`](./examples/dsl/README.md) 提供经过脱敏的应用 DSL 示例，包括 IDMP 模型调用和多分支智能助手示例。示例不会在部署时自动导入；使用前需安装相应的本地插件并配置自己的服务凭据。

## 文档

- [Windows + Docker Desktop 部署指南](./docs/commercial/WINDOWS-DOCKER-DEPLOYMENT.md)
- [商业发行检查清单](./docs/commercial/RELEASE-CHECKLIST.md)
- [授权组件说明](./commercial-license/README.md)
- [第三方依赖声明](./commercial-license/THIRD-PARTY-NOTICES.md)

## 支持范围

当前发布候选验证的默认部署路径为 PostgreSQL + Weaviate，并包含 API、Web 和授权 Gateway 三张定制镜像。其他可选数据库、向量库或云服务 Profile 不在当前默认验收范围内，需要部署方自行完成兼容性验证。

本授权体系属于普通商业防护，不承诺抵抗拥有 Windows 管理员权限并能够修改源码、替换二进制文件和重新构建全部组件的攻击者。

## 许可证与声明

本项目包含开源组件及独立开发的商业授权组件。根目录 [`LICENSE`](./LICENSE)、第三方版权声明和 [`commercial-license/THIRD-PARTY-NOTICES.md`](./commercial-license/THIRD-PARTY-NOTICES.md) 继续适用。正式商业发行前，发行方应完成商用条款、商标、SBOM 和第三方许可证复核。
