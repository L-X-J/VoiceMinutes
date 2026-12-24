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
  Library --> Models[移动端模型下载与安装]
  Models --> Local[本机转写与分人]
  Pipeline --> Local
  Local --> Rename
  ASR --> Save[提交逐字稿与检查点]
  Save --> Rename[立即核对发言人姓名]
  Save --> Markdown[整场生成 Markdown 或分段整理与汇总]
  Rename --> Markdown
  Rename --> Apple[iOS 本机生成 Markdown 草稿]
  Apple --> Edit
  Markdown --> Edit[本机编辑或预览对话修订]
  Edit --> Store
  Store --> Export[选择内容、生成预览与导出]
```

- `Store` 串行提交不可变的 JSON 快照。会议模型保存本场发言人映射、笔记、原始及校对文本、进度、断点和最近十个被替换的纪要版本。聊天消息和密钥不进会议备份。删除会议先保存元数据，失败则恢复列表，避免先删除音频导致丢失。
- `Pipeline` 每次操作持有一个可取消的客户端。先持久化 Filetrans 任务编号再轮询。转写完成后立刻保存发言人与逐字稿。纪要使用发言人显示名、时间和逐字稿。改名、合并标签或校订逐字稿前会提示暂停生成，防止迟到的响应覆盖用户修改。
- `MarkdownProcessor` 通过文字服务请求 Markdown。任务快照保存提示词、模型身份和推理强度，按输入摘要隔离分段缓存。生成时只暂显流式草稿，完整响应才替换原稿。阅读与导出使用相同的 Markdown 语法。详见[模型流程](models.md)和[浏览器传输边界](web-ai.md)。
- [LocalMinutesJob](../lib/ai/local_minutes.dart) 仅由 iOS 会议详情手动发起。它和云端流程共用[逐字稿读取、切分及指纹](../lib/ai/minute_source.dart)，本机输入另带段落编号。按模型预算串行整理和分层合并，每次请求独立会话。分段笔记、结果及指纹只存于内存，生成结束和保存前均核对会议编号、逐字稿、发言人和原纪要。确认保存时沿用 `Store.replaceMarkdown` 和历史版本，结束该会议暂停的云端文字任务，保留转写信息。失败、取消或放弃草稿均不改会议。
- 读取旧库或恢复备份时，[兼容代码](../lib/legacy_minutes.dart)在本机将旧纪要及历史转换为 Markdown。已有正文时保留原文，将转换结果放入历史。详见[数据迁移](data-migration.md)。
- 浏览器使用 Flutter Router 和默认 hash 策略。地址中只出现本地会议编号、视图和设置分类。页面宽度小于 750 个逻辑像素时使用单页，较宽时会议库与详情并排。详情可用宽度达到 736 且文字缩放允许时，逐字稿与纪要同时可见。分隔条支持拖动、双击复位和辅助技术调节。逐字稿和会议库按需构建。
- [统一窗口](../lib/ui/desktop_window.dart)承载设置、导出与分享、AI 对话修订。可用尺寸达到 900 × 480 个逻辑像素时居中显示，否则占满屏幕。变更窗口大小只切换排版，表单、选项和对话仍由原页面持有。浏览器返回和前进由[路由代理](../lib/ui/browser_routes.dart)处理，先检查未保存的改动。导出预览和文件写入共用同一份所选内容快照，调整选项时才重新生成。
- JS 生产包使用本地 CanvasKit、字体和解码模块。Wasm 包包含 JS 后备入口，未启用跨源隔离时 Skwasm 单线程运行。保留 JS 生产路径以减少额外构建和部署体积，未做足以判定运行速度优劣的基准比较。

## 移动端离线模型

Android 和 iOS 共享 [版本清单](../assets/offline_asr/manifest.json)。`python3 tool/prepare_offline_asr.py` 对照锁定的 VoxWeave 检查原包、包内路径、五个文件的长度与摘要以及附带声明。正常构建不拉取模型。模拟器可另加 `--stage build/asr-probe`，按清单中的主备顺序下载并验证原包。暂存目录使用应用内部的短文件名，仅用于本地安装。

每个包的 `primary` 是 Cloudflare R2 上的完整地址，使用 `https://file.voiceminutes.icxl.net/models/v1/` 下的上游原文件名。`fallback` 是对应的 GitHub Release 地址。构建时直接打包清单。主源暂时失败最多重试两次后切换，备用源最多重试一次。坏包不启用，换源只重下受影响的包。手动重试时保留能续传的源和已验证的包，缺少可续传数据的包优先回到 R2。更换版本前应逐包核对主备源的长度、SHA-256、Range 返回的 206 与实际字节，并检查主源缓存命中。上传和域名变更需单独确认。

`vm/offline_models` 独立于录音和会议处理。Android 14 起用用户发起的数据传输任务，网络切换后只使用系统为该任务新分配的网络。旧版本用 WorkManager。iOS 将重试和换源请求提前交给后台 URLSession，通过 `earliestBeginDate` 指定最早重试时间。原生层持久化网络许可、每包进度和来源，完成长度及摘要校验后交给 Flutter。应用回到前台时重新读取任务，传输过程中每 500 毫秒核对一次。下载器不接触会议标识。

重试前，Android 的 `snapshot` 可返回 `retainedBytes`，按包统计完整文件或可续传的部分文件，每包只计一次。Flutter 仅在版本一致时使用该值，缺少该字段时只扣除本地完整压缩包占用的空间。安装空间和 64 MiB 余量仍需预留。

应用私有目录 `offline-asr/<版本>/` 下的 `downloads` 保存模型包。Dart isolate 再次核对摘要，流式解压允许的条目到 `installing`，五份文件全部验证后才重命名为 `ready`。识别前复核实际文件。模型目录位于会议音频目录之外，升级、备份恢复或安装中断不会覆盖其他版本。只有原会议页面持有一次性离线转写授权，离开应用后失效。

## 每次调用的计量

`UsageSession` 把一次任务内的实际请求关联到同一会议。传输层为每次尝试建立 `UsageCall`，在流式帧中合并最新计数，完成或中断时结算一次。文件转写使用稳定的任务摘要处理恢复轮询。模型单价、币种、金额和来源一起写入 `UsageRecord`，展示时不重新定价。只有允许的标量和枚举进入记录。加密库和 VMB1 复用会议 JSON，旧记录缺少该字段时按空列表读取。

生成成功与任务状态保存完毕后，会议库显示合并后的用量提示。首次正式生成的提示标志保存在本地设置。修订请求有独立用量记录，是否应用文档不影响已发生的调用。

## 兼容性与限制

| 能力 | Android | iOS | Chrome / Edge |
|---|---|---|---|
| 录音、标记、中断恢复 | 前台服务、通知 | AVFoundation，来电可能中断 | HTTPS 或 localhost，已写入的 5 秒块可恢复 |
| 导入和回听 | 系统选择器及分享，MediaCodec | 系统文件和分享，AVAudioEngine | 选择、拖放、WebCodecs、Web Audio，格式取决于浏览器 |
| 文件转写 | 长音频可选 AAC / WAV | WAV | 长音频 MP3 Worker，短音频 WAV |
| 原生发言人、核对、纪要、修订与估价 | 同一 Dart 工作流 | 同左，另支持 Apple 智能本机生成纪要 | 同 Android，自定义服务须允许 CORS |
| 长任务 | 支持后台处理服务 | 转写及云端纪要在 iOS 26 起申请持续后台执行，受限时仅短时执行。导入和本机纪要保持前台 | 保持页面打开，刷新后重新输入密钥并手动续查 |
| 会议与凭据 | Drift、Keystore | Drift、Keychain | IndexedDB、Web Crypto，API Key 仅在内存中 |
| 导出 | 系统分享 | 系统分享 | 下载、可用时系统分享、单独下载原件 |
| 备份 | VMB1 | VMB1 | VMB1，标准化 PCM，原始容器另存 |

桌面原生端当前没有录音实现。扩展 Windows、macOS 或 Linux 时在平台入口接入原生音频及文件生命周期，再按[平台开发文档](platform-plugins.md)验证。无需复制会议、模型、纪要或界面逻辑。

## 验收资料

[迁移进度](migration-progress.md) · [数据迁移](data-migration.md) · [部署](web-deployment.md) · [长录音报告](audio-benchmarks.md) · [验证记录](verification.md)
