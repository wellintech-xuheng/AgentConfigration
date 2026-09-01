# 产品手动部署与授权说明

本文适用于 Windows 10/11 + Docker Desktop。请按顺序完成操作，不要跳过步骤。

如果这台电脑以前已经安装过 `DifyCommercialLicenseAgent`，不要再次执行本文第 3 节。尚未上传授权且旧版容器未创建的电脑，请改用 [客户旧版未授权安装迁移说明](./CUSTOMER-UNACTIVATED-MIGRATION.md)；已经上传过授权或已有业务数据时，请联系软件提供方获取正式升级方案。

## 1. 下载部署文件

打开下面的 GitHub Releases 正式下载页面：

<https://github.com/wellintech-xuheng/AgentConfigration/releases/latest>

在页面的 **Assets** 区域下载以下两个文件：

```text
agent-configuration-online-2026.09.01-1d7b3096296d.zip
agent-configuration-online-2026.09.01-1d7b3096296d.zip.sha256
```

不要下载页面中的 `Source code (zip)` 或 `Source code (tar.gz)`，它们不是部署包。

也不要使用 `git clone` 或仓库页面的 `Download ZIP` 代替正式部署包。这些源码下载不包含预编译的自包含 Windows Agent，不能完成安装；正式部署包会使用 `payload/windows-agent/manifest.json` 校验 Agent 的文件大小和 SHA-256。

将两个文件放在同一个目录，然后按下面操作：

1. 在文件资源管理器中打开这两个文件所在的文件夹；
2. 点击文件夹顶部的地址栏；
3. 输入 `pwsh` 后按回车；
4. 在打开的 PowerShell 7 窗口中，完整复制并执行下面这一条命令：

```powershell
if ((Get-FileHash -LiteralPath '.\agent-configuration-online-2026.09.01-1d7b3096296d.zip' -Algorithm SHA256).Hash -ieq ((Get-Content -LiteralPath '.\agent-configuration-online-2026.09.01-1d7b3096296d.zip.sha256' -Raw).Trim() -split '\s+')[0]) { Write-Host '部署包校验通过，可以继续解压。' -ForegroundColor Green } else { Write-Host '部署包校验失败，请重新下载这两个文件。' -ForegroundColor Red }
```

这是一整条命令，请从 `if` 开始复制到最后一个 `}`，一次性粘贴后按回车。只有显示绿色的
“部署包校验通过，可以继续解压”后才能继续。

完整解压 ZIP，并把解压后的整个目录放到固定位置，例如：

```text
D:\AgentConfiguration
```

不要只复制其中某个子目录。部署完成后也不要移动或删除该目录，产品数据保存在该目录下。

## 2. 准备运行环境

部署电脑需要提前安装并启动：

- Docker Desktop，并使用 Linux 容器；
- PowerShell 7.4 或更高版本；
- WSL 2。

客户电脑不需要安装 .NET SDK 或 .NET Runtime。

在开始菜单中找到 PowerShell 7，右键选择 **以管理员身份运行**，进入解压后的目录：

```powershell
Set-Location 'D:\AgentConfiguration'
```

根据实际解压位置修改上面的路径，然后检查环境：

```powershell
pwsh --version
wsl.exe --status
docker version
docker compose version
```

`docker version` 必须同时显示 Client 和 Server 信息。如果没有 Server 信息，请先启动 Docker Desktop，
等待 Docker Engine 启动完成后再继续。

## 3. 安装授权服务

保持当前管理员 PowerShell 7 窗口，执行：

```powershell
pwsh -File .\commercial-license\scripts\Install-WindowsAgent.ps1
```

安装成功后检查服务：

```powershell
Get-Service DifyCommercialLicenseAgent
Get-NetTCPConnection -State Listen -LocalPort 19443
```

服务状态应为 `Running`，并且能看到 TCP 19443 正在监听。

该安装命令只允许在一台电脑首次部署时执行一次。安装成功后不要再次运行，也不要删除：

```text
%ProgramData%\DifyCommercialLicense
%ProgramFiles%\DifyCommercialLicense
```

## 4. 生成机器码申请文件

继续执行：

```powershell
pwsh -File .\commercial-license\scripts\Get-MachineCode.ps1 -OutputPath .\license-request.json
```

当前目录会生成：

```text
license-request.json
```

把该文件原样发送给软件提供方，并说明需要：

- 永久授权；或
- 期限授权及到期日期。

不要打开、编辑或重新保存 `license-request.json`。软件提供方会返回一个以 `.license.json` 结尾的授权文件。

## 5. 生成部署配置

执行：

```powershell
pwsh -File .\commercial-license\scripts\Prepare-CommercialDeployment.ps1
```

脚本会自动生成运行所需的配置和内部密码。

网页默认使用本机 80 端口。如果 80 端口已经被其他软件占用，打开：

```text
docker\.env
```

把下面这一项改成未占用的端口，例如 8099：

```env
EXPOSE_NGINX_PORT=8099
```

如果 443 端口被占用，同时修改：

```env
EXPOSE_NGINX_SSL_PORT=8443
```

首次管理员密码可以在同一个文件中设置：

```env
INIT_PASSWORD=请填写高强度密码
```

也可以保持为空，首次打开网页时再设置。

如果配置脚本提示 `docker\.env` 或 `commercial-license.env` 已存在，不要删除或覆盖。请先确认这台电脑
是否已经部署过本产品，并联系软件提供方处理。

## 6. 启动产品

先检查配置：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml config --quiet
```

命令没有报错后，执行：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml up -d --build
```

首次运行需要下载并构建 Docker 镜像，时间可能较长。命令结束后检查服务状态：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml ps
```

主要服务应显示为 `Up` 或 `healthy`。如果服务仍在启动，可以等待一会后再次执行 `ps`。

默认使用 80 端口时，执行：

```powershell
Invoke-RestMethod http://127.0.0.1/health/live
Invoke-RestMethod http://127.0.0.1/license/machine
```

如果使用 8099 端口，执行：

```powershell
Invoke-RestMethod http://127.0.0.1:8099/health/live
Invoke-RestMethod http://127.0.0.1:8099/license/machine
```

第一条命令应返回 `status` 为 `ok`，第二条命令应显示机器码和设备公钥。

## 7. 上传授权文件

收到软件提供方返回的 `.license.json` 文件后，在浏览器打开：

```text
http://127.0.0.1/license
```

如果使用 8099 端口，则打开：

```text
http://127.0.0.1:8099/license
```

在授权页面中：

1. 点击选择文件；
2. 选择收到的 `.license.json` 文件；
3. 点击上传并等待验证；
4. 页面显示授权成功后刷新网页；
5. 按页面提示创建管理员账号和工作区。

授权文件不能编辑或重新保存，也不能复制到另一台电脑使用。

上传成功后可以检查授权状态。默认 80 端口时执行：

```powershell
Invoke-RestMethod http://127.0.0.1/license/status | Format-List
```

如果使用 8099 端口，则执行：

```powershell
Invoke-RestMethod http://127.0.0.1:8099/license/status | Format-List
```

输出中的 `state` 应当是 `valid`。如果不是 `valid`，请把完整输出发送给软件提供方。

## 8. 允许局域网访问

查询本机局域网 IP：

```powershell
Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '127.*' }
```

假设本机 IP 是 `192.168.1.8`，其他电脑可以访问：

```text
http://192.168.1.8/
```

如果使用 8099 端口：

```text
http://192.168.1.8:8099/
```

如果本机可以打开、其他电脑无法打开，请检查 Windows 防火墙和局域网是否允许访问该网页端口。不要把
授权服务的 TCP 19443 端口开放给整个局域网。

## 9. 日常启动和停止

停止产品：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml down
```

重新启动：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml up -d
```

不要在 `down` 命令后添加 `-v` 或 `--volumes`。不要删除或清空：

```text
docker\volumes
%ProgramData%\DifyCommercialLicense
```

这些目录包含产品数据和授权状态。删除、移动或覆盖它们可能造成数据丢失或授权失效。

## 10. 出现问题时需要提供的信息

如果部署失败，请保留错误窗口，并执行：

```powershell
docker version
docker compose -p dify-commercial -f .\docker\docker-compose.yaml ps
docker compose -p dify-commercial -f .\docker\docker-compose.yaml logs --tail 200
Get-Service DifyCommercialLicenseAgent
Get-NetTCPConnection -State Listen -LocalPort 19443
```

把完整输出和错误截图发送给软件提供方。

请不要通过以下方式处理故障：

- 不执行 `docker compose down -v`；
- 不删除 `docker\volumes`；
- 不删除授权目录；
- 不重新运行授权服务首次安装脚本；
- 不编辑机器码申请文件或授权文件。
