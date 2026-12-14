# 声笺 1.1 跨平台架构

Android、iOS、Web 从同一个 [main.dart](../lib/main.dart) 启动，使用同一份 pubspec、Riverpod 状态和 Material 主题。保留原有 Kotlin、Swift 和 C++ 实现，避免变更应用身份、安装签名、密钥槽及历史磁盘格式。

## 数据流

```mermaid
flowchart TB
  App[VoiceMinutes] --> Library[LibraryPage 与 DetailPage]
  Library --> Store[Store / Meeting / Segment]
  Store --> Vault[Vault 与音频分块]
  Store --> Pipeline[Pipeline]
  Pipeline --> ASR[一次整场 ASR 与云端分人]
  ASR --> Save[提交逐字稿与检查点]
  Save --> Rename[立即核对发言人姓名]
  Save --> Free[自由 Markdown · 整场生成或分段整理与汇总]
  Free --> Edit
  Save --> Proof[结构化纪要 · ADK 校对]
  Proof --> D[提取决议]
  Proof --> A[提取待办]
  D --> Check[核对原文证据、个人发言与分批汇总]
  A --> Check
  Check --> Edit[本机编辑或预览对话修订]
  Edit --> Store
  Store --> Export[选择内容、生成预览与导出]
```

- `Store` 串行提交不可变的 JSON 快照。会议模型保存本场发言人映射、笔记、原始及校对文本、证据编号、进度、断点和最近十个被替换的纪要版本。聊天消息和密钥不进会议备份。删除会议先保存元数据，失败则恢复列表，避免先删除音频导致丢失。
- `Pipeline` 每次操作持有一个可取消的客户端。先持久化 Filetrans 任务编号再轮询。转写完成后立刻保存发言人与逐字稿。结构化模式仅改显示名不会中断生成。自由 Markdown 以显示名、时间和逐字稿为输入，变更后须核对。修改逐字稿或合并标签会暂停依赖旧输入的工作，防止迟到的响应覆盖用户修改。
- `MinuteProcessor` 复用 ADK 串并行编排、结构化输出、长文本分批和证据验证。个人总结在证据核查阶段一同生成。已完成的并行分支可保留进度。切换服务或模型会检查已有任务的模型身份。详见[模型流程](models.md)和[浏览器传输边界](web-ai.md)。
- 自由 Markdown 直接通过同一文字服务请求原始文本。任务快照包含提示词、模式、模型身份和推理强度。分段缓存按输入摘要隔离。生成时只暂显流式草稿，原始响应完整落盘后保留独立的十版历史。阅读与导出使用相同的 Markdown 语法，原文不经过结构化解析。
- 浏览器使用 Flutter Router 和默认 hash 策略。地址中只出现本地会议编号、视图、纪要模式和设置分类。页面宽度小于 750 个逻辑像素时使用单页，较宽时会议库与详情并排。详情可用宽度达到 736 且文字缩放允许时，逐字稿与纪要同时可见。分隔条支持拖动、双击复位和辅助技术调节。逐字稿和会议库按需构建。
- [统一窗口](../lib/ui/desktop_window.dart)承载设置、导出与分享、AI 对话修订。可用尺寸达到 900 × 480 个逻辑像素时居中显示，否则占满屏幕。变更窗口大小只切换排版，表单、选项和对话仍由原页面持有。浏览器返回和前进由[路由代理](../lib/ui/browser_routes.dart)处理，先检查未保存的改动。导出预览和文件写入共用同一份所选内容快照，调整选项时才重新生成。
- JS 生产包使用本地 CanvasKit、字体和解码模块。Wasm 包包含 JS 后备入口，未启用跨源隔离时 Skwasm 单线程运行。保留 JS 生产路径以减少额外构建和部署体积，未做足以判定运行速度优劣的基准比较。

## 每次调用的计量

`UsageSession` 把一次任务内的实际请求关联到同一会议。传输层为每次尝试建立 `UsageCall`，在流式帧中合并最新计数，完成或中断时结算一次。文件转写使用稳定的任务摘要处理恢复轮询。模型单价、币种、金额和来源一起写入 `UsageRecord`，展示时不重新定价。只有允许的标量和枚举进入记录。加密库和 VMB1 复用会议 JSON，旧记录缺少该字段时按空列表读取。

生成成功与任务状态保存完毕后，会议库显示合并后的用量提示。首次正式生成的提示标志保存在本地设置。修订请求有独立用量记录，是否应用文档不影响已发生的调用。

## 兼容性与限制

| 能力 | Android | iOS | Chrome / Edge |
|---|---|---|---|
| 录音、标记、中断恢复 | 前台服务、通知 | AVFoundation，来电可能中断 | HTTPS 或 localhost，已写入的 5 秒块可恢复 |
| 导入和回听 | 系统选择器及分享，MediaCodec | 系统文件和分享，AVAudioEngine | 选择、拖放、WebCodecs、Web Audio，格式取决于浏览器 |
| 文件转写 | 长音频可选 AAC / WAV | WAV | 长音频 MP3 Worker，短音频 WAV |
| 原生发言人、核对、纪要、修订与估价 | 同一 Dart 工作流 | 同左 | 同左，自定义服务须允许 CORS |
| 长任务 | 支持后台处理服务 | 建议保持前台 | 保持页面打开，刷新后重新输入密钥并手动续查 |
| 会议与凭据 | Drift、Keystore | Drift、Keychain | IndexedDB、Web Crypto，API Key 仅在内存中 |
| 导出 | 系统分享 | 系统分享 | 下载、可用时系统分享、单独下载原件 |
| 备份 | VMB1 | VMB1 | VMB1，标准化 PCM，原始容器另存 |

桌面原生端当前没有录音实现。扩展 Windows、macOS 或 Linux 时在平台入口接入原生音频及文件生命周期，再按[平台开发文档](platform-plugins.md)验证。无需复制会议、模型、纪要或界面逻辑。

## 验收资料

[迁移进度](migration-progress.md) · [数据迁移](data-migration.md) · [部署](web-deployment.md) · [长录音报告](audio-benchmarks.md) · [验证记录](verification.md)
