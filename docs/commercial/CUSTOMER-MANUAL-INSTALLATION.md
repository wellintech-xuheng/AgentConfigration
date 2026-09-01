# 客户手动安装与授权操作说明

本文适用于发行方通过正式发布流程生成并提供的 Windows + Docker Desktop 手动安装包。只有取得正式发布
ZIP 及其同名校验文件后才能按本文部署。请严格按顺序操作；不要使用本文以外的清理、重装或删除数据命令
处理授权问题。

## 1. 获取正式交付包

客户必须使用软件供应方通过正式发布流程生成并提供或上传到 GitHub Releases 的完整在线发布 ZIP，并同时取得同名
`.zip.sha256` 校验文件。GitHub 仓库的普通 `git clone`、网页中的“Download ZIP”以及自动生成的
“Source code (zip/tar.gz)”都不是客户安装包：这些来源不包含预编译的自包含 Windows Agent，不能完成授权
Agent 安装。预编译 Agent 的实际大小和 SHA-256 以发布包内 `payload/windows-agent/manifest.json` 为准。

解压前自动核对 ZIP 的 SHA-256。以下示例把文件名替换为实际发布文件名：

```powershell
$zipPath = (Resolve-Path -LiteralPath '.\dify-commercial-online-2026.09.01.zip').Path
$checksumPath = $zipPath + '.sha256'
$expectedHash = ((Get-Content -LiteralPath $checksumPath -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
$actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($expectedHash -notmatch '^[0-9a-f]{64}$' -or $actualHash -cne $expectedHash) {
  throw '发布 ZIP 的 SHA-256 校验失败，停止部署。'
}
```

只有脚本没有报错时才能完整解压发布 ZIP；请勿只复制 `docker`、`commercial-license` 或 `payload` 子目录。

必须把完整发布目录放在固定、长期保留的本地路径，例如 `D:\AgentConfiguration`。不要从“下载”、临时目录、
会被自动清理或同步覆盖的目录直接部署。当前版本的 PostgreSQL、Redis、Weaviate 和应用文件默认保存在
仓库内的 `docker\volumes`；部署后移动、覆盖或删除仓库目录，会使数据不可见或造成数据丢失。

## 2. 安装前准备

部署电脑必须满足：

- Windows 10/11；
- Docker Desktop 已安装、已启动，并切换到 Linux 容器；
- PowerShell 7.4 或更高版本，命令名称为 `pwsh`；
- 能够访问 Docker 镜像仓库和构建所需的软件源；当前版本不是完整离线安装包；
- 当前 Windows 用户具有本机管理员权限。

客户电脑不需要安装 .NET SDK 或 .NET Runtime；Windows Agent 已预编译在正式发布 ZIP 的
`payload\windows-agent` 中。

当前手动安装版尚无 Windows Server + Docker Desktop 的真实验收证据，不把 Windows Server 列为客户部署的
承诺范围。如现场是 Windows Server，请先停止并由交付方单独确认容器运行方案。

Windows 自带的 PowerShell 5.1 不受支持。请在开始菜单中找到 PowerShell 7，右键选择“以管理员身份运行”，
然后进入解压后的仓库根目录。

先确认环境：

```powershell
pwsh --version
docker version
docker compose version
```

`docker version` 必须同时显示 Client 和 Server 信息。如果没有 Server 信息，请先启动 Docker Desktop，等待
Docker Engine 完全就绪后重试。

当前版本使用 Docker 内部的 PostgreSQL、Redis 和 Weaviate，不占用宿主机的 5432、6379、8080 等端口，
一般不会与电脑已有的 SQL Server 或 Redis 冲突。需要重点确认网页端口：当前 Compose 默认映射宿主机
TCP 80 和 TCP 443；即使 `NGINX_HTTPS_ENABLED=false`，443 的宿主机端口映射仍然存在。

部署前可检查端口占用：

```powershell
Get-NetTCPConnection -State Listen -LocalPort 80,443 -ErrorAction SilentlyContinue |
  Select-Object LocalAddress,LocalPort,OwningProcess
```

## 3. 安装 Windows 授权代理

在管理员 `pwsh` 中、仓库根目录下执行：

```powershell
pwsh -File .\commercial-license\scripts\Install-WindowsAgent.ps1
```

该步骤会创建本机唯一设备身份、安装 `DifyCommercialLicenseAgent` Windows 服务、配置 Docker Gateway
访问本机 Agent 所需的 mTLS 证书，并创建仅允许 Docker Desktop 虚拟网络访问 TCP 19443 的防火墙规则。

安装完成后可检查：

```powershell
$agentService = Get-CimInstance Win32_Service -Filter "Name='DifyCommercialLicenseAgent'"
$agentListener = @(Get-NetTCPConnection -State Listen -LocalPort 19443 -ErrorAction SilentlyContinue)
$agentService | Select-Object Name,State,ProcessId,PathName
$agentListener | Select-Object LocalAddress,LocalPort,OwningProcess
if ($agentService.State -ne 'Running' -or $agentListener.Count -eq 0 -or
    @($agentListener | Where-Object OwningProcess -ne $agentService.ProcessId).Count -ne 0) {
  throw 'TCP 19443 监听进程不是正在运行的授权 Agent 服务。'
}
```

服务状态应为 `Running`，并且 19443 的 `OwningProcess` 必须等于该服务的 `ProcessId`。仅看到任意进程占用
19443 不能证明 Agent 正常。

> **重要：** `Install-WindowsAgent.ps1` 只用于一台电脑的首次安装。安装成功后严禁为了排错再次运行，
> 否则可能触发身份保护而拒绝执行。也不要删除或修改 `%ProgramData%\DifyCommercialLicense`。

## 4. 导出机器码申请文件

继续执行：

```powershell
pwsh -File .\commercial-license\scripts\Get-MachineCode.ps1 `
  -OutputPath .\license-request.json
```

仓库根目录会生成：

```text
license-request.json
```

将该文件原样发送给授权提供方，等待授权提供方返回扩展名为 `.license.json` 的授权文件。
`license-request.json` 包含申请版本、产品标识、机器码和设备公钥，不包含设备私钥，但仍应通过双方约定的
安全渠道传输。

不要编辑、格式化或重新保存该 JSON，也不要拿其他电脑生成的申请文件代替。

## 5. 生成本地部署配置

执行：

```powershell
pwsh -File .\commercial-license\scripts\Prepare-CommercialDeployment.ps1
```

脚本会创建以下不应提交到 Git 的本地文件，并生成随机内部密钥：

```text
docker\.env
docker\envs\commercial-license.env
```

如需预设首次管理员密码，可使用文本编辑器打开 `docker\.env`，修改：

```env
INIT_PASSWORD=请填写现场约定的高强度密码
```

也可以保持为空，在网页首次初始化时设置管理员账号和密码。

网页默认使用宿主机 TCP 80。如果 80 已被占用，可在 `docker\.env` 中修改：

```env
EXPOSE_NGINX_PORT=8099
```

如果宿主机 TCP 443 已被占用，即使当前不启用 HTTPS，也必须把宿主机映射端口改为其他未占用端口，例如：

```env
EXPOSE_NGINX_SSL_PORT=8443
```

这不会自动启用 HTTPS；只是避免 Compose 因 443 端口绑定失败而无法启动。未来正式配置 HTTPS 时，再按部署
策略设置证书和实际 HTTPS 端口。

这里修改的是宿主机访问端口，不要修改容器内部 PostgreSQL、Redis 或 Weaviate 端口。修改后下文所有
访问地址都应使用实际端口。

## 6. 构建并启动容器

在仓库根目录执行：

```powershell
docker compose -p dify-commercial `
  -f .\docker\docker-compose.yaml `
  up -d --build
```

首次构建和拉取镜像可能需要较长时间。命令返回后继续检查，不要仅凭 `up` 命令结束就判断部署成功：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml ps
```

等待主要服务进入 `Up` 或 `healthy` 状态。可重复执行上述命令观察状态。如果某个服务反复重启，查看日志：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml logs --tail 200
```

默认端口为 80 时，在本机验证 Gateway 存活、Agent 连通和授权入口：

```powershell
Invoke-RestMethod http://127.0.0.1/health/live
$machine = Invoke-RestMethod http://127.0.0.1/license/machine
Invoke-WebRequest -UseBasicParsing http://127.0.0.1/license
```

若设置了 8099，则改为：

```powershell
$machine = Invoke-RestMethod http://127.0.0.1:8099/license/machine
Invoke-RestMethod http://127.0.0.1:8099/health/live
Invoke-WebRequest -UseBasicParsing http://127.0.0.1:8099/license
```

继续把 Gateway 返回的机器身份与刚导出的申请文件核对：

```powershell
$request = Get-Content -LiteralPath .\license-request.json -Raw | ConvertFrom-Json
if ($machine.machineCode -ne $request.machine_code -or
    $machine.devicePublicKey -ne $request.device_public_key) {
  throw 'Gateway 返回的机器码或设备公钥与 license-request.json 不一致。'
}
```

`/health/live` 应返回 `status=ok`，`/license/machine` 必须成功返回并通过上述身份核对。未上传授权时业务处于
锁定状态是正常现象；只打开静态 `/license` 页面不足以证明 Windows Agent 已连通。

## 7. 局域网访问与 Windows 防火墙

查询本机局域网 IPv4 地址：

```powershell
Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object { $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '127.*' }
```

选择与客户局域网同网段的物理网卡地址，例如 `192.168.1.8`。访问地址为：

```text
http://192.168.1.8/license
```

使用 8099 时为：

```text
http://192.168.1.8:8099/license
```

如果本机可以打开、其他电脑无法打开，请检查：

- 两台电脑是否在同一局域网且网络路由可达；
- Windows 当前网络配置文件和防火墙入站规则；
- 交换机、无线接入点是否启用了客户端隔离；
- 页面实际端口是否与 `EXPOSE_NGINX_PORT` 一致。

仅在客户安全策略允许时，为实际 Web 端口创建局域网入站规则。不要把授权 Agent 的 19443 端口直接开放给
整个局域网；安装脚本已经按 Docker Desktop 虚拟网段创建了受限规则。

## 8. 上传授权文件

收到授权提供方返回的 `.license.json` 文件后：

1. 在部署电脑或同一局域网电脑打开上述 `/license` 地址；
2. 在授权页面选择授权文件；
3. 点击上传并等待验证结果；
4. 页面显示授权有效后刷新；
5. 进入首次初始化，创建管理员账号和唯一工作区。

授权文件可以改文件名，但不能修改文件内任何字符。授权严格绑定当前电脑的机器码和设备公钥，复制到其他
电脑不会生效。

## 9. 日常启停和数据保护

停止容器：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml down
```

重新启动：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml up -d
```

`down` 不会删除默认位于 `docker\volumes` 的绑定目录数据。**仍然严禁追加 `-v` 或 `--volumes`**；该参数
会删除 Compose 管理的可选具名卷，也绝不能通过删除或清空 `docker\volumes` 来排错。

还必须遵守：

- 不删除、移动、复制或手工修改 `%ProgramData%\DifyCommercialLicense`；
- 不删除或替换 `%ProgramFiles%\DifyCommercialLicense` 下的 Agent；
- 不编辑授权 JSON；
- 不在另一台电脑复用授权或复制授权状态目录；
- 不重新运行首次安装脚本；
- 不通过删除数据库、Docker 卷或授权状态来处理授权错误。
- 不移动、覆盖或删除原部署仓库目录；升级必须在原部署目录按正式升级流程进行；
- 升级或维护前同时备份 `docker\volumes` 和 `%ProgramData%\DifyCommercialLicense`，并妥善保护备份。

## 10. 常见问题

### Docker 启动不了或没有 Server 信息

启动 Docker Desktop，确认使用 Linux 容器，并等待 Docker Engine 就绪后重新运行 `docker version`。
WSL 无响应时应先恢复 Docker Desktop/WSL，再继续部署，不要删除项目数据。

### 网页端口绑定失败

通常是宿主机 80 或 443 端口已占用。将 `docker\.env` 中的 `EXPOSE_NGINX_PORT` 改为未占用端口（例如
8099）；如果 443 被占用，同时把 `EXPOSE_NGINX_SSL_PORT` 改为未占用端口（例如 8443），然后重新运行
`docker compose ... up -d`。如果已经产生了其他错误，先用 `docker compose ... ps` 和
`logs --tail 200` 确认具体失败服务。

### 安装脚本提示服务或状态目录已经存在

这通常说明该电脑已经安装过授权 Agent。不要删除服务或 `%ProgramData%\DifyCommercialLicense`，也不要
强制重装。保留现场状态，将完整错误信息交给授权提供方判断是继续原安装还是执行正式升级流程。

### 授权页提示 Agent 不可用

检查：

```powershell
Get-Service DifyCommercialLicenseAgent
Get-NetTCPConnection -State Listen -LocalPort 19443
docker compose -p dify-commercial -f .\docker\docker-compose.yaml ps
```

不要通过开放 19443 给整个局域网、删除证书或重装 Agent 绕过问题。

### 上传授权返回 `binding_mismatch`

授权文件不是依据本机当前的机器码和设备公钥签发。重新运行 `Get-MachineCode.ps1` 导出申请文件，发送给
授权提供方重新签发；不能手工修改旧授权。

### 状态为 `clock_rollback`

系统时间或本机受保护的可信时间状态发生回退或损坏。保持现场，不要修改授权状态目录，也不要反复上传授权；
联系授权提供方处理。

### 容器运行但业务仍被锁定

先确认授权文件是否上传成功，并把授权页面显示的状态、`docker compose ... ps` 和相关日志交给授权提供方。
不要执行 `down -v`，也不要删除数据库或授权状态。

### 知识库向量化或模型调用报错

如果错误中出现模型服务 `429`，通常是所配置模型的限流或额度问题，不是本地授权问题；如果出现向量库
`403`，应检查当前部署配置和向量库凭据。保留完整错误信息和请求时间后联系技术支持。

## 11. 交付完成确认

完成部署后至少确认：

- `DifyCommercialLicenseAgent` 服务为 `Running`；
- TCP 19443 由授权 Agent 监听；
- Compose 主要服务正常运行；
- 本机和允许的局域网客户端均能打开 `/license`；
- 上传的授权状态为有效；
- 管理员可以登录并创建唯一工作区；
- 已记录仓库提交号、Web 端口、局域网 IP 和部署日期；
- 已明确告知现场人员禁止 `down -v`、禁止删除授权状态、禁止重跑首次安装脚本。
