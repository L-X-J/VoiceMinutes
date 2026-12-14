# 声笺 1.1.2+11 开发与发布记录

## 发布基线

2026-12-14 独立核对 GitHub main、v1.1.1 和生产站 version.json，均指向 `ce2b31d8b8fefc53da4f22fd400c99f87637fa2b`，正式版本 1.1.1+10。检查时尚无 v1.1.2。上一版的 [Web](https://github.com/L-X-J/VoiceMinutes/actions/runs/49220343996)、[Android](https://github.com/L-X-J/VoiceMinutes/actions/runs/49220343999)、[iOS](https://github.com/L-X-J/VoiceMinutes/actions/runs/49220343980)、[签名及升级](https://github.com/L-X-J/VoiceMinutes/actions/runs/49220343567)、[打包](https://github.com/L-X-J/VoiceMinutes/actions/runs/49222581046)和 [Pages](https://github.com/L-X-J/VoiceMinutes/actions/runs/49222705809) 均成功。

使用 Java 21、Build Tools 36.0.0 在本机对照官方 SHA256SUMS 验证两个旧 APK。应用 ID 为 `net.icxl.app.voiceminutes`，版本号 10。两包证书 SHA-256 均为 `7513824df008577bad47056cad7eca5048652e8fad29bb1f14707a11d5f15dd9`。

| 1.1.1 基线文件 | 架构 | 文件 SHA-256 |
| --- | --- | --- |
| VoiceMinutes-1.1.1.apk | arm64-v8a、armeabi-v7a、x86_64 | `7ad71c3dc0b44a908e8c8bb9adc39093bbfc20d147d49ce46b59aef2a1b71f34` |
| VoiceMinutes-1.1.1-arm64.apk | arm64-v8a | `ff4bb7be47f8e8a29702998f9ac5c89d2d29bcbc3194b1fcf2b0a0e4975992bd` |

## 设计和验收边界

- 保留单一 Flutter 工程、原生音频接口、旧库、备份格式和应用签名。设置、导出、修订共用响应式窗口，浏览器只记录视图和本地会议标识。
- 用量随会议加密保存。按调用标识去重，保留重试和取消的有效计量，不回填旧账。费用按来源和币种分别汇总。首次提示只来自正式会议成功提交的生成任务。
- 测试只使用合成数据、拦截的模拟模型响应和隔离浏览器。签名交给已有 android-release 环境。未启用 Pages 初始化，不变更 DNS。
- 本地环境 Linux，未提供 KVM 或 Xcode。Android 和 iOS 模拟器需依靠 Actions。真实计费、私人会议、真机及现场音频质量均不属于模拟验证。

## 实现和复现

- [窗口与路由](../lib/ui/desktop_window.dart)统一管理遮罩、焦点、键盘、未应用修订和尺寸变化。保留当前会议的播放控制器与文档状态。导出支持结构化、自由 Markdown、SRT 和单独的录音，文本生成期间仍可导出已有文档。
- [用量](../lib/usage.dart)和[价格快照](../lib/ai/usage_price.dart)分离。流式、非流式、Filetrans 轮询和分段调用均按调用标识保存。价格、排除项和估价限制见[计量说明](models-prices.md)。
- 使用同源存储中的可信来源和原始内容、录音校验保护演示数据。已编辑、已产生用量、经恢复或无法验证的记录继续保留。旧用户直接打开工作区。正式会议首次生成才给出提示词入口。
- 下载入口只接受对应版本和仓库的正式 Android 附件。接口不可用时可打开最新正式发布页。[图文指南](guide.md)与[界面截图](screens/README.md)使用合成数据。离线 HTML 由 tool/manual.py 生成，33 幅图片内嵌，38 个不同链接通过本地锚点和格式检查。

## 本地验证 · 2026-12-14

| 类别 | 实测与边界 |
|---|---|
| 基础构建 | Flutter 3.50.3、Dart 3.14.3。锁定依赖解析成功，flutter analyze 无问题。JS release 和 WebAssembly release 均已构建，后者含 JS 回退文件，版本 1.1.2+11。 |
| 单元测试 | flutter test 全部 265 项通过，包含下列 Widget 和模拟服务测试。npm test 另 15 项通过。actionlint 通过。 |
| Flutter Widget | 导出、修订、设置、缩放和大字体、键盘焦点与退出保护、旧数据、用量展开、提示词入口及关于页面。首轮导出测试的逻辑视口未达到桌面宽度，修正测试的像素比和窗口后全量复测通过。 |
| 模拟服务 | 文字 JSON、SSE、缓存和推理、长文本、Agent、取消、重试、断点、价格和密文恢复。浏览器拦截一次 Markdown 生成与六次修订，弃稿后确认原稿未变、重新载入仍有七次用量，提示未重复。模拟 Filetrans 一次提交、两次查询只计一次。 |
| 浏览器 | Linux Chrome 159.0.8154.58、Edge 159.0.4402.55。1920×1080、1440×900、1280×720、1024×768、768×1024、390×844 和 360×800。浅深主题、录音与回放、导入、历史前进后退、Esc、缩放和草稿、长文档、多轮对话、双击只下载一次。七档缩放时实测播放未停。录音使用浏览器合成麦克风。 |
| 输入法 | 旧构建曾在中文候选回车时误弹发送确认，增加浏览器组合输入保护。修复构建在 Chrome 与 Edge 均通过候选回车、提交中文、Shift+Enter、普通回车、125% 视口缩放与像素比检查。使用 Chromium 输入事件模拟，未操作实体输入法候选窗。 |
| 旧版升级 | 两浏览器使用已核验的 1.1.1 Web 包进行同源升级。保留修改过或音频不完整的示例、同名用户导入及旧设置。全清后刷新不重建。Chrome 还验证 VMB1 同编号恢复保护。 |
| Android 原生 | 本机运行带地址和未定义行为检查的 stereo48_test.cpp 通过。模拟器脚本先在一次性 API 35 环境授予通知权限，在旧版导入合成录音，再执行保留数据的覆盖安装。 |

## 正式发布核验

构建提交与生产发布必须以 [main 工作流](https://github.com/L-X-J/VoiceMinutes/actions?query=branch%3Amain) 和 [v1.1.2 发布记录](https://github.com/L-X-J/VoiceMinutes/releases/tag/v1.1.2) 为准。本文随源码一起封版。签名、Kotlin、模拟器、上传后摘要、生产资源与下载入口的实测结果在构建后核对，不能从上表的本机测试推断。iOS 保留构建及模拟器测试，无公开安装包。未调用真实付费模型，未做实体设备验收。

### 发布前补充复测

Chrome 在不写截图时会让指针停留在发送图标上，Flutter 的悬停提示优先消费 Esc。复现后统一了带图与无图测试的指针位置，先等待第六轮草稿出现，移出悬停区域后按一次 Esc。JS 和 WebAssembly 均已验证弹出离开确认，弃稿后七笔用量保留且正文未被覆盖。应用逻辑未改动。发布构建以包含此测试的同一提交为准。

### Android 文件选择器

[第一次模拟器升级检查](https://github.com/L-X-J/VoiceMinutes/actions/runs/49231658346)在准备 1.1.1 测试数据时停在系统试听面板。DocumentsUI 的试听按钮无障碍描述也含文件名。改为匹配实际文件名文本并优先选中标题，明确排除预览图标。增加三项选择器回归，仍须在旧包中成功导入、看到会议标题，覆盖安装并重新找到同一个标题才算通过。此前的签名包不用于正式发布。

候选应用代码已在 Chrome、Edge 跑完完整浏览器脚本，包括旧版同源升级、加密文件、回听与中断恢复、模拟 AI 和客户端下载。最终 Flutter 清单按测试注册位置识别出 104 个 Widget 用例和 161 个其他自动化用例，共 265 个，均通过。
