# 从本地录音到会议纪要

[下载六页 PDF](recording-flow.pdf) · [查看对应版本的源码](https://github.com/L-X-J/VoiceMinutes/tree/v1.0.3) · [对照 1.0.2 旧版](https://github.com/L-X-J/VoiceMinutes/blob/f7522a9fe87d6a1961f72e8c052512128236822f/docs/recording-flow.md) · [使用指南](guide.md) · [模型与费用](models-prices.md)

适用于声笺 Android **1.0.3（构建号 5）**。以下以导入一场新会议为主线。点图可以放大查看。

**为什么刚解码，上传前又要压缩？** 导入时，声笺把不同来源的录音统一保存成可按时间读取的 PCM，方便回听、定位原句和再次处理。准备上传时，Filetrans 对满 5 分钟的录音默认使用 AAC，减少传输量。即使 M4A 内部是 AAC，这条路径也会从本机 PCM 重新编码。

**想省掉压缩等待，可以在确认页选「直接上传 WAV」。** 声笺从本机 PCM 边读边传，网络较慢时总用时可能更长。在「设置」中关闭「长录音压缩上传」可以修改默认方式。关闭「本机录音加密」只省去音频加解密。

| 想了解什么 | 看哪张图 |
| --- | --- |
| 一小时会议从选文件到出纪要 | [01 全程概览](#01-全程概览) |
| 导入阶段在等什么，是否已上传 | [02 本机导入](#02-本机导入) |
| 哪些录音会压缩，5 分钟整怎么算 | [03 上传格式](#03-上传格式) |
| 何时申请凭证、上传、分发言人和取回逐字稿 | [04 整场转写](#04-整场转写) |
| 哪些步骤并行，长会议怎样汇总 | [05 纪要生成](#05-纪要生成) |
| 暂停后怎样继续，会不会重复收费 | [06 中断与恢复](#06-中断与恢复) |

## 01 全程概览

![流程图。一小时会议导入后本机保存约 115.2 MB 的 PCM，确认云端处理后上传约 22 MB 的 AAC，整场转写后用文字生成纪要。](flow/01-overview.svg)

**「上传录音」按钮先打开本机导入流程。** 没有开启自动处理时，导入完成就可以回听，点「转写并生成纪要」并确认后才向百炼发送录音。已开启自动处理并配置密钥时，新会议可以直接开始云端处理。更换处理模型或需临时改用整场转写等情况仍会提示确认。

一小时的数据量按十进制 MB 估算。本机 PCM 每秒有 16,000 个单声道采样，每个采样 2 字节，合计 115.2 MB。AAC 目标码率为 48 kbps，理论载荷 21.6 MB，另有帧头和实际码率差异。**本机仍需保留 PCM 副本**，选文件时要预留存储空间。流量减少也不等于识别费用同比下降。

## 02 本机导入

![时序图。声笺取得文件读取授权，系统选择音轨并按需解码，转换后逐块写入本机。成功后登记会议，取消时清理暂存文件。](flow/02-local.svg)

- **导入文件。** Android 读取第一条音轨。压缩音轨交给系统解码器，原始 PCM 直接读取。已符合 16 kHz、单声道、16 位 PCM 的数据可以直接写入。其他格式按需混音、转换采样率和位深。对可随机读取的 M4A、MP4 文件，若第一条音轨为 48 kHz 双声道 AAC-LC，优先使用 Android NDK 在原生层进行解码及混音降采样。格式或系统解码器不适配时回到通用路径。
- **本机保存。** 导入时每 30 秒音频写一个块，最后一块可以更短。写入完成后，声笺将暂存目录改名，再把会议登记到本机会议库。取消或失败会清理暂存数据，原文件不变。
- **录音入口。** 点「立即录音」由麦克风前台服务采集 PCM，按需转换采样率，每 2 秒保存一块，结束时保存尾段。此后与导入文件走相同的云端处理流程。
- **本机加密。** 音频默认按块加密。关闭后，新音频以明文保存在应用私有目录，旧音频不变。分享导入可以只改本次。逐字稿、纪要和处理断点始终加密保存。

## 03 上传格式

![流程图。默认 Filetrans 满五分钟可选 AAC 或 WAV，短于五分钟用 WAV。同步模型直接发送整段 WAV。超过两小时的新会议保留在本机。](flow/03-formats.svg)

| 语音识别模型 | 新会议时长 | 实际发送方式 |
| --- | --- | --- |
| `qwen-audio-3.1-asr-flash-filetrans`（默认） | 短于 5 分钟，或 5 至 120 分钟选择直传 | 先取得上传凭证。添加 WAV 文件头，按需读取 PCM，作为一个文件流式上传。 |
| 同上 | 5 分钟至 120 分钟，含两端，选择压缩（默认） | 先完成 AAC-LC 编码，再取得上传凭证，上传一个带 ADTS 帧头的 AAC 文件。 |
| `qwen-audio-3.1-asr-flash` | 最长 5 分钟 | 整段 WAV 转为 Base64，放入一次同步请求，开启发言人区分。 |
| `qwen-audio-3.1-understanding` | 最长 10 分钟 | 同步发送整段 WAV 和分角色转写提示。 |

同步模型不走临时存储。超出所选同步模型上限、仍在两小时内时，用户可确认仅本次改用 Filetrans。超过两小时的新会议仍能本机保存和回听。服务端当次授权也可能限制文件大小。

## 04 整场转写

![时序图。声笺先在内存中完成 AAC 编码，再取得百炼临时凭证并上传，随后提交整场任务，保存编号、轮询并下载结果。](flow/04-filetrans.svg)

**一小时导入后有 120 个本机音频块，但只提交一个转写任务。** 选择压缩时，Android 原生端直接读取本机音频，同一个编码器连续处理整场 PCM，每次读取最多 30 秒，遇到加密块先在本机解密。声笺在内存中收齐压缩数据，随后才申请上传凭证。压缩期间尚未上传音频，也不会把 AAC 写回会议目录。选择直传时则跳过这一步，仍然保持整场单任务。

| 步骤 | 交互与结果 |
| --- | --- |
| 取得授权 | 向北京百炼请求临时上传凭证，校验存储地址、私有权限、防覆盖要求和文件大小。 |
| 上传录音 | 用授权表单向指定 OSS 临时存储发送一个文件。百炼 API Key 不会随表单发给 OSS。 |
| 提交任务 | 上传成功后，将临时文件地址交给 Filetrans，启用发言人区分。收到任务编号后立即记入本机断点。 |
| 等待结果 | 轮询任务状态。成功后通过签名链接下载逐句结果。临时输入链接有效期 48 小时，结果下载链接有效期 24 小时。链接到期不等于文件已删除。 |
| 保存逐字稿 | 按时间排列发言，建立本场匿名编号，标记不同发言人之间的重叠，保留起止时间、原始转写和可编辑文字。 |

发言人标签只在本场内使用。声笺不保存跨会议声纹，模型仍有可能把同一人分成不同标签。可以在「发言人」页回听后手动合并或改名。

## 05 纪要生成

![时序图。逐块校对，然后并行提取决议与提案、待办，汇合后核查原句。多块按时间分组汇总，保存带引用的纪要。](flow/05-minutes.svg)

声笺通过 ADK Dart 在本机安排任务。默认文字模型为 `qwen-plus`。发给模型的逐字稿包含原句编号、匿名发言人编号、开始时间、重叠标记和当前文字。本机设置的姓名映射不单独发送，但原话可能包含人名。

每个步骤单独指定严格 JSON Schema。应用通过 SSE 分批接收文字，等模型正常结束并收到结束标记后才解析。在生成过程中持续收到数据时，单次请求可以超过原来的 120 秒。断流或超时不会自动重发。正文格式不符或输出超长截断时，最多额外请求一次简短结果。

1. **按文字长度切块。** 按时间依次处理。下一句将使累计长度超过 3,600 个 UTF-16 代码单元，或当前块已有 72 条时，另起一块。超长单句只在请求中临时拆开，最终引用仍指向原句。这一步只切文字。
2. **校对和提取。** 先校对，再并行提取「决议与提案」和「待办」。两路都成功后才核查。每块通常需要 4 次文字模型调用，缓存命中、重试和多块汇总会改变实际次数。
3. **核查和合并。** 模型对照原文核查。声笺检查引用编号、数字、否定词、负责人和期限，过滤缺少证据的条目，部分存疑内容单列。多块按时间顺序每组最多 4 份草稿，附引用原句逐轮汇总。单独余下的一份直接进入下一轮。
4. **保存和回听。** 最终写入概述、分人摘要、决议、提案、待办及存疑事项。通过校验的修订只应用到未手改的句子，保留原始转写。点引用可按时间戳回听。

## 06 中断与恢复

![流程图。已有逐字稿只处理文字，已保存任务编号继续查询，只有本机音频则重新准备上传，导入未完成则重新选文件。](flow/06-resume.svg)

导入和云端处理会尝试启动 Android 前台服务，切换应用或锁屏后可继续工作。系统省电限制、强制停止或服务失效仍可能中断任务。重开应用后在原会议中继续。

- **已有完整逐字稿。** 继续处理时，可复用模型、提示和输入均匹配的已验证结果。主动选择「重新生成纪要」会清除处理断点，按当前逐字稿重新整理，无需再次发送音频。
- **已有任务编号。** 优先点「继续查询原任务」。连续查询约一小时仍未完成时，客户端可暂停查询，保留任务编号。主动「重新提交」会放弃原编号，可能再次计费。
- **未取得任务编号。** 只有本机音频时，重试会重新准备上传，不能从中断的字节继续。若提交请求已发出但未收到明确答复，先检查百炼任务记录和用量。
- **本机导入尚未完成。** 回到首页重新选择文件。导入进度与云端流程进度分别计算，云端排队时没有精确的剩余时间。

## 实现位置

下列链接固定到 `v1.0.3`，便于对照图片和源码。

| 环节 | 对应实现 |
| --- | --- |
| 选择文件、保存和确认处理 | [main.dart][main] · [store.dart][store] · [import_progress.dart][progress] |
| 本机解码、转换与存储 | [AudioImport.kt][import] · [aac_import.cpp][ndk] · [ImportPcm.kt][pcm] · [AudioVault.kt][audio] · [RecordingService.kt][mic] |
| 模型选择和音频编码 | [pipeline.dart][pipeline] · [catalog.dart][catalog] · [aac.dart][aac] · [AacEncoder.kt][encoder] |
| 临时上传与发言人区分 | [temporary_audio.dart][upload] · [file_transcription.dart][file] · [bailian.dart][cloud] · [speaker_windows.dart][speaker] |
| 纪要、断点及后台服务 | [workflow.dart][adk] · [minutes.dart][minutes] · [minute_schema.dart][schema] · [vault.dart][vault] · [ProcessingService.kt][service] |

[main]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/main.dart
[store]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/store.dart
[progress]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/import_progress.dart
[import]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/kotlin/net/icxl/app/voiceminutes/AudioImport.kt
[pcm]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/kotlin/net/icxl/app/voiceminutes/ImportPcm.kt
[audio]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/kotlin/net/icxl/app/voiceminutes/AudioVault.kt
[mic]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/kotlin/net/icxl/app/voiceminutes/RecordingService.kt
[pipeline]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/pipeline.dart
[catalog]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/catalog.dart
[aac]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/aac.dart
[encoder]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/kotlin/net/icxl/app/voiceminutes/AacEncoder.kt
[upload]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/temporary_audio.dart
[file]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/file_transcription.dart
[cloud]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/bailian.dart
[speaker]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/speaker_windows.dart
[adk]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/workflow.dart
[minutes]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/minutes.dart
[vault]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/vault.dart
[service]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/kotlin/net/icxl/app/voiceminutes/ProcessingService.kt
[ndk]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/android/app/src/main/cpp/aac_import.cpp
[schema]: https://github.com/L-X-J/VoiceMinutes/blob/v1.0.3/lib/ai/minute_schema.dart
