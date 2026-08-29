# 商业发行检查清单

只有以下项目都有当前证据时，才能标记正式发行：

- 四个 .NET 授权测试项目全部通过；
- Windows Agent 自包含 `win-x64` 发布成功，服务安装、ACL、防火墙和监听在真实管理员环境验证；
- 无授权、永久授权、期限授权、7 天宽限、过期、时间回拨和状态损坏行为符合设计；
- 实际 Windows Agent 与 Linux Gateway 经 mTLS 完成拒绝、上传、放行和重启保持；
- 已安装客户升级验证原机器码和设备公钥保持不变，组件阶段到达 `AwaitingLicense`，授权完成阶段达到
  `Committed` 并获得内部授权 204，同时覆盖 Agent/Gateway 升级失败的真实回滚；
- 第二台真实 Windows 机器复制授权文件、Docker 卷和可复制状态后仍不能使用；
- API 授权边界、Celery 门禁和单工作区测试通过；
- Web 离线能力测试、TypeScript 检查和生产镜像构建通过；
- Compose 渲染、nginx 配置、锁定态启动和授权态核心路径探针通过；
- DSL 示例不含秘密、客户数据、知识库数据或可用凭据；
- Git 跟踪文件、历史、Docker 构建上下文和最终镜像不含 `.env`、PFX、客户授权、设备私钥、签发私钥、
  数据库或运行卷；
- 所有构建镜像和关键依赖固定版本并生成 SBOM；
- 根许可证、第三方声明和发行方商用条款完成法律复核。

在本仓库的 API、Web 和授权 Gateway 三张定制镜像均已构建后，可生成不纳入 Git 的 SPDX 清单：

```powershell
pwsh -File .\commercial-license\scripts\Generate-ReleaseSbom.ps1
```

输出默认位于已忽略的 `commercial-license/artifacts/sbom`，应随正式发行制品归档，而不是提交到源码仓库。
默认清单只覆盖这三张定制镜像。若需选择其它镜像，可显式传入：

```powershell
pwsh -File .\commercial-license\scripts\Generate-ReleaseSbom.ps1 -Image `
  dify-commercial-api:local,dify-commercial-web:local,dify-commercial-license-gateway:local
```

GitHub/Gitee 地址和凭据只用于最后推送，不应写入源码、`.env`、脚本或证据文件。
