# 浏览器中的语音与纪要服务

## 运行边界

Flutter Web 和移动端都使用 `adk_dart 2026.12.12` 的 `adk_core.dart` 入口。它声明排除了仅限本机的依赖。默认的结构化纪要由 `MinuteProcessor` 完成，个人发言概括和原句证据检查在核查步骤中执行。某个提取分支失败时，等待另一分支保存断点后才报告错误。

1.1.1 新增 `MarkdownProcessor`。它与结构化工作流共用整场转写、文字服务和推理参数。已转写的会议只提交文字，不再读取或上传录音。自由 Markdown 把系统提示词、逐字稿、发言人编号及显示名和相对时间发给所选文字服务，直接读取模型输出的正文。长文档按发言顺序分段整理，再用同一份系统提示词汇总。已完成的分段结果按输入和模型配置匹配，断点与结构化流程分开存储。详见[两种生成模式](models.md)。

系统提示词、已完成的分段结果、Markdown 和两种历史记录在 IndexedDB 中加密保存。流式正文在最后一帧和结束标记通过检查前只供预览。密钥只存在当前页面内存中。新版加密备份可能包含提示词及任务快照，请妥善保管。打开文档不会下载外部图片。HTML 不会被执行，外部网页仅在确认目标后打开。

选择整场转写后，五分钟以内（不含五分钟）通过 WAV 上传，较长录音按五秒窗口从本地读取 16 kHz 单声道 PCM16，由独立 Worker 连续编码成约 48 kbps MP3。Web 上传两小时的编码体积约 43.2 MB。浏览器的 `BrowserClient` 会缓冲请求，压缩块、拼接的请求体和浏览器内部副本均会占用内存。解码失败、空间不足或浏览器中止页面时不能保证任务继续。为保留统一的时长、单声道和单次任务语义，当前没有对用户文件启用未经采样率和音轨验证的透传。移动端保留已有 Android AAC / WAV 选择及 iOS WAV 路径。

云端返回任务编号后先写入会议断点，再查询。重新打开页面需重新填写相应密钥，选择原会议继续查询。已收到编号的任务不会重新上传。没有收到编号的超时不能推断未计费，应先检查百炼任务记录。若上传已完成，停止等待不等于撤销云端请求。

## 请求与凭据

1.1.0 验收期间于 2026-12-14 使用生产站 Origin 发出无密钥 HTTP OPTIONS 预检，下表为当日响应。预检没有验证实际推理、上传、下载和计费。

| 目标 | 预检 | 浏览器传输 |
| --- | --- | --- |
| 北京默认百炼 Chat Completions，兼容模型列表 | 200，允许该方法及请求头 | 直连 |
| 北京默认百炼多模态、提交转写、任务状态 | 200，允许该方法及请求头 | 直连 |
| 北京默认百炼 getPolicy、原生模型列表 GET | 403 | 同源 Pages Function |
| DeepSeek 官方 Chat Completions | 200，允许该方法及请求头 | 直连 |
| 自定义 HTTPS Chat Completions | 由用户指定服务决定 | 只直连。服务需允许站点 Origin、POST、Authorization 和 Content-Type |
| 北京业务空间 | 未用真实工作空间验证 | 文字直连，语音、任务和目录使用同源转发 |
| 百炼临时 OSS 与结果 | 未使用真实签名 | 同源转发，无百炼密钥 |

`functions/api/relay.js` 仅接受同源 POST。它逐项校验 HTTPS 主机、方法、路径、查询和请求类型，禁止重定向，重建有限的上游请求头，流式转发数据，不打印或持久化请求。签名放在请求头中，不写入站点访问路径。转发层能接触相应请求中的密钥、音频、任务和结果，仅在信任站点、Cloudflare 和服务商且已获授权时使用。代理不提供任意自定义服务地址，也不承接纪要提示词、证据规则或任务编排。跨域失败后不自动改用另一路径重发付费请求。仅静态部署无法使用中转端点。

MP3 模块沿用原 Web 版的 `@breezystack/lamejs 1.2.7`。它按 LGPL-3.0 单独分发，未修改的模块可替换为同接口的 `web/vm_lame.js`，上游地址、许可和声明见 [licenses.txt](../web/licenses.txt)。项目自身许可未变。

## 可复现测试

从仓库根目录使用已配置 Flutter、Python Playwright 和浏览器的环境运行。脚本可通过 BROWSER 指定 Chrome 或 Edge 可执行文件。浏览器脚本会拦截所有 HTTP 请求并模拟响应，无需真实密钥。

```sh
flutter pub get
flutter test test/ai_workflow_test.dart test/aac_vault_test.dart test/file_transcription_test.dart test/pipeline_test.dart test/temporary_audio_test.dart test/sdr_test.dart test/catalog_test.dart test/text_stream_test.dart test/text_endpoint_test.dart
flutter test test/markdown_pipeline_test.dart test/markdown_revision_test.dart test/minute_preferences_test.dart
node --test tool/relay.test.mjs
python3 tool/web_ai_test.py
python3 tool/web_ai_test.py --wasm
```

1.1.0 验收时（2026-12-14），原有 Flutter 用例 66 项通过，Node 转发测试 4 项通过。Chrome 159.0.8154.58、Edge 159.0.4402.55 均跑通 JS 与 Wasm 两种独立 Dart 浏览器探针。实际执行五分钟合成音频分块压缩、HTTP 请求构造、流式解析和 ADK 调度。模拟结果均为一次策略请求、一次 MP3 上传、一次提交、两次查询和下载、两次并行自定义文字服务请求。该测试未访问真实模型或生产 Pages，不能代替全应用界面及真实服务验收。
