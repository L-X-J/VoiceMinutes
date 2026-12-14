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

- [ ] 共享录音与导入、拖放、暂停恢复、音量波形、标记、播放定位、倍速、取消和异常恢复。
- [ ] 复用 Flutter 文件转写及纪要流程，兼容旧 Web 任务和时间单位，覆盖百炼、DeepSeek、自定义服务、推理强度、估价、编辑和证据回听。
- [ ] 迁移原网页的示例、搜索、收藏、归档、笔记、任务、说话人筛选、快捷键、可调阅读区、原件及 Markdown/TXT/SRT 导出，保留移动导出预览与分享。
- [ ] 验证同源旧库、配额、刷新、备份、浏览器实测、30 秒至 120 分钟样本、JS/Wasm、Pages、Android 和 iOS。
- [ ] 替代验收后移除旧客户端，核验正式签名和发布产物，再发布正式版。
