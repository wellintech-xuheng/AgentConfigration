# 客户旧版未授权安装迁移说明

本文只适用于以下情况：旧版授权服务已经安装，但尚未上传授权文件，旧版产品容器也没有成功创建。迁移会保留原机器码和设备公钥，不需要重新申请机器码。

如果电脑已经上传过授权、已经存在业务数据，或者下面的检查结果与说明不一致，请停止操作并联系软件提供方，不要自行删除旧目录。

## 1. 下载并解压新版部署包

打开：

<https://github.com/wellintech-xuheng/AgentConfigration/releases/latest>

在 **Assets** 中下载产品 ZIP 和同名 `.sha256` 文件。不要下载 `Source code`。

校验通过后，把新版完整解压到一个新的固定目录，例如：

```text
E:\myproduct\AgentConfiguration-new
```

不要覆盖或移动旧目录。在迁移完成前，旧目录必须保留。

## 2. 打开管理员 PowerShell 7

在开始菜单找到 PowerShell 7，右键选择 **以管理员身份运行**，进入新版目录：

```powershell
Set-Location 'E:\myproduct\AgentConfiguration-new'
```

检查 Docker Desktop 和旧授权服务：

```powershell
docker version
Get-Service DifyCommercialLicenseAgent
Test-Path -LiteralPath "$env:ProgramData\DifyCommercialLicense\license.json"
```

必须满足：

- `docker version` 同时显示 Client 和 Server；
- 授权服务状态为 `Running`；
- 最后一条命令返回 `False`。

如果最后一条返回 `True`，不要继续。本说明不适用于已经上传过授权的电脑。

## 3. 执行未授权安装迁移

在新版目录执行：

```powershell
pwsh -File .\commercial-license\scripts\Migrate-UnactivatedWindowsAgent.ps1
```

脚本会自动确认旧 Agent 版本和从未激活状态，保留原机器身份，迁移三份内部证书，并把 Windows 服务中的旧目录引用切换到新版目录。发生错误时会自动恢复旧版。

成功时会显示 `Windows Agent and mTLS files migrated`，并在新版根目录生成：

```text
unactivated-migration-transaction.txt
```

不要修改或删除该文件。此时迁移还没有最终提交，必须继续完成下面的运行验证。

## 4. 生成新版部署配置

执行：

```powershell
pwsh -File .\commercial-license\scripts\Prepare-CommercialDeployment.ps1
```

如需修改网页端口或首次管理员密码，按《产品手动部署与授权说明》修改 `docker\.env`。

## 5. 启动新版产品

先检查配置：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml config --quiet
```

然后启动：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml up -d --build
```

检查状态：

```powershell
docker compose -p dify-commercial -f .\docker\docker-compose.yaml ps
```

主要服务显示为 `Up` 或 `healthy` 后再继续。

## 6. 提交迁移

网页使用默认 80 端口时执行：

```powershell
pwsh -File .\commercial-license\scripts\Finalize-UnactivatedWindowsAgentMigration.ps1 -PublicBaseUri 'http://127.0.0.1/'
```

如果网页端口改成 8099，则执行：

```powershell
pwsh -File .\commercial-license\scripts\Finalize-UnactivatedWindowsAgentMigration.ps1 -PublicBaseUri 'http://127.0.0.1:8099/'
```

该命令会验证新版授权服务监听、新版 Gateway 的三份证书挂载、真实 mTLS、原机器身份以及未授权锁定状态。只有显示 `migration committed` 才表示迁移完成。

最终确认期间脚本会短暂创建一条名称以 `DifyCommercialLicenseMigration-` 开头的 Windows 防火墙规则，用于在事务提交前阻止授权上传；成功后会自动删除。如果电脑在此阶段断电或命令报错，不要手工删除该规则或改动授权服务，直接按第 9 节运行恢复命令。

## 7. 生成机器码并上传授权

重新生成一份机器码申请文件：

```powershell
pwsh -File .\commercial-license\scripts\Get-MachineCode.ps1 -OutputPath .\license-request.json
```

机器身份没有变化，所以之前基于同一机器码签发、但尚未上传的有效授权文件仍可使用。收到授权文件后，按《产品手动部署与授权说明》在授权网页选择并上传。

## 8. 何时可以删除旧目录

满足下面全部条件后，旧目录才可以删除：

- 第 6 步已经显示 `migration committed`；
- 新版网页和授权页面可以打开；
- `Get-Service DifyCommercialLicenseAgent` 显示 `Running`；
- 新版 `docker compose ... ps` 状态正常；
- 已确认旧目录中没有需要保留的业务数据。

不要删除：

```text
%ProgramData%\DifyCommercialLicense
%ProgramFiles%\DifyCommercialLicense
新版目录\docker\volumes
```

## 9. 迁移未提交时恢复旧版

如果迁移脚本提示需要恢复，或第 6 步始终无法通过，在新版目录执行：

```powershell
pwsh -File .\commercial-license\scripts\Recover-UnactivatedWindowsAgentMigration.ps1
```

恢复完成后不要删除事务目录，把完整错误输出发送给软件提供方。

如果故障发生在迁移已经记录提交、但授权服务尚未成功恢复监听的最后阶段，同一恢复命令会安全地继续启动并验证新版授权服务，不会把已经提交的迁移倒退回旧版。命令结束前请勿手工删除事务文件、证书文件或 Windows 服务。
