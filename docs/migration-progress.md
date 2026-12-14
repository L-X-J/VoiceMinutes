# 声笺 1.1.0 统一工程迁移记录

## 修改前检查 · 2026-12-14

基线为远端 main 的 6afd955，1.0.6+8。回退可检出该提交，旧版 Web 在替代验收前保留，不能在回退时删除新旧数据库。以下是检查清单和计划，完成状态以文末实测记录为准。

| 范围 | 基线与兼容性 | 迁移动作 |
|---|---|---|
| Flutter | Dart 3.14，CI Flutter 3.50.3，Material、Riverpod、Store、Meeting、Segment | 同入口，同主题，同状态。按窗口宽度组合会议库、详情和播放器 |
| 文件与平台 | main、store、exports、vault、ai/catalog、ai/bailian 直接依赖 dart:io。lib 无直接 dart:ffi，Drift NativeDatabase 经 sqlite3 使用原生库。Platform 判断集中在 main/store | 条件导入隔离目录、文件分享、数据库、HTTP。Web 显式提供能力，避免按浏览器所在系统调用原生服务 |
| vm/audio | store、detail、ai/aac 建通道，recorder、main、updates 调用。Android Kotlin 的录音/处理前台服务、MediaCodec、分块加密、JNI PCM、分享导入；iOS Swift 的 AudioBridge、AudioEngine、AudioVault、AudioBackup | 保留移动通道协议、ID net.icxl.app.voiceminutes、签名、权限和生命周期。Web 实现录音、分块、导入、回放、下载、恢复，不承诺关页继续 |
| 数据 | 移动 v1.db AES-GCM，storage_v1、bailian、minutes_endpoint_v1 安全槽。Web VoiceMinutes-web v1，library/items 与 audio 按 id 存 Blob，无额外加密，Key 仅内存 | 保留移动格式。Web 新库加密、校验、失败重试、密钥丢失保护及备份。按同源同浏览器迁移，保留旧库 |
| AI | adk_dart 仅用于 workflow.dart 的串行和并行调度，IOClient、Isolate.run、TransferableTypedData 需隔离。Filetrans 临时 OSS、任务编号和结果、文字流、结构化校验、分批证据、费用、模型切换和对话修订位于 lib/ai 和 pipeline | 用可移植 Dart 共享编排，保留并行完成后再失败和断点语义。保留 1.0.6 转写完立即改名，不做声纹。Web 自定义地址仅直连 |
| 部署 | webapp 下 Vite、React、idb、MP3 worker、Node 本地服务、Pages Functions、api.mjs 混有业务处理，deploy.mjs 含域名首次配置 | 拆出受限代理与部署，构建 build/web，验证版本、路由、资源与 API，保留 Release 和手动发布。原 Android / iOS CI 与 tool/release.sh 继续验证 |
| 验收 | test 有 Dart、Widget、模拟 HTTP、断点、导出和 Vault 测试；Android 有 Kotlin 与 C++，iOS 有 RunnerTests。tool 含签名发布、APK 检查、截图和手册脚本。docs 有历史实测、隐私、机型限制和价格表 | 新增浏览器、迁移和跨端测试。历史报告不计入 1.1.0。正式签名需要原证书，当前环境无签名文件或 Cloudflare 变量，GitHub Secrets 列表接口返回 403，无法据此判断远端是否配置 |

## 功能迁移清单

- [x] 共享录音与导入、拖放、暂停恢复、音量波形、标记、播放定位、倍速、取消和异常恢复。
- [x] 复用 Flutter 文件转写及纪要流程，兼容旧 Web 任务和时间单位，覆盖百炼、DeepSeek、自定义服务、推理强度、估价、编辑和证据回听。
- [x] 迁移原网页的示例、搜索、收藏、归档、笔记、任务、说话人筛选、快捷键、可调阅读区、原件及 Markdown/TXT/SRT 导出，保留移动导出预览与分享。
- [x] 验证同源旧库、配额故障注入、刷新、备份、浏览器交互、30 秒至 120 分钟样本、JS/Wasm 与本地 Pages。
- [ ] 生产 Pages 及自定义域名验证、移动真机及原签名升级验收。
- [ ] 替代验收后移除旧客户端，核验正式签名和发布产物，再发布正式版。

## 进度快照 · 2026-12-14

当前为 1.1.0+9 候选版。[草稿 PR #1](https://github.com/L-X-J/VoiceMinutes/pull/1) 的分支是 `refactor/flutter-unified-1.1`。基线审计先于实现提交，见 995fcd0。正式版仍为 1.0.6。未向生产域名推送或发布新 Release。

| 阶段 | 已提交的工作 | 入口 |
|---|---|---|
| 2–4 平台与工作流 | 条件导入隔离 IO。保留移动原生通道，自研 Web 音频、加密存储和文件桥。adk_core 可在 JS 与 Wasm 运行，复用 ADK 与原 Pipeline | [架构与平台矩阵](architecture.md)、[平台适配](platform-plugins.md)、[模型和代理](web-ai.md) |
| 5 响应式界面 | 按可用宽度重组会议库、逐字稿、纪要及播放器，保留手机导航，增加纪要历史版本 | [截图](screens/README.md)、[操作指南](guide.md) |
| 6 迁移 | 同源复制和逐字节校验旧音频，原库保留，会议与迁移标记原子提交。Web Locks 阻止第二个页面干扰进行中的任务 | [迁移](data-migration.md)、[备份](web-files.md) |
| 7 浏览器 | Chrome、Edge 均完成 JS 与 Wasm 交互、音频、模拟模型与迁移验证。选择 JS 作为生产包 | [验收记录](verification.md)、[长音频实测](audio-benchmarks.md) |
| 8 部署 | 构建目录改为 build/web，根目录 functions 提供受限转发。Wrangler 本地验证通过。仓库凭据的[只读检查](https://github.com/L-X-J/VoiceMinutes/actions/runs/49201673349)在访问 Pages 时返回 HTTP 403、代码 10000 | [部署指南](web-deployment.md) |
| 9–11 验收、移除与发布 | 生产环境尚未核验。原 webapp/ 只作替代比对和回退参考，新版的运行、测试和发布均不依赖此目录 | [签名说明](android-distribution.md)、[iOS](ios.md) |

### 最终代码核验

提交 9a206e2 的应用已用不含 webapp/ 的源码副本独立构建，182 项 Flutter 测试及 Chrome 回归通过。Node 12 项通过。Android 调试构建、原生测试、模拟器启动通过。iOS 模拟器在禁用签名时出现钥匙串 -34018，恢复 Xcode 模拟器本地签名后首次启动和重启均通过。详见[验证记录](verification.md)与[截图](screens/README.md)。两小时测试使用合成音频与模拟服务，未发送真实会议或调用计费接口。

## 接续顺序

1. 从本分支读取最新提交和检查结果。发布负责人需在 GitHub 配置有目标账户 Pages 编辑权限的令牌并核对账户 ID。首次建站还要有目标域的 Zone 读取和 DNS 编辑权限。先在 Actions 勾选 check_access 只读重查。不要把令牌或签名文件写入 Git、工单或日志。
2. 按部署指南执行受控部署。检查默认域名和自定义域名的提交、版本、首页、关键资源哈希、路由回退与 API 拒绝响应。在生产同源的测试配置文件中验证迁移和旧用户数据边界。付费模型须另获授权才可实测。
3. 确认新版替代旧客户端后，单独提交删除 webapp/ 以及仅供旧工程使用的脚本与文档，保留根目录 functions、平台资源、许可与所有历史。回滚部署时保留两套浏览器数据库。
4. 使用原签名证书构建通用与 ARM64 APK。使用 main 自带的 [android-release 工作流](../.github/workflows/android-release.yml)，该工作流曾[成功构建 1.0.6](https://github.com/L-X-J/VoiceMinutes/actions/runs/49203471873)。1.1.0 仍需单独构建和核验。核对 SHA256SUMS、包标识、签名、旧版覆盖安装及真机数据后，按同一提交发布 1.1.0 和产物，再查 Release 触发的生产站验证。
