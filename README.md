<div align="center">
<img src="assets/branding/icon-rounded.png" width="90" alt="声笺应用图标" />

# 声笺 · VoiceMinutes

录下讨论，从逐字稿回听原话，用 Markdown 整理决议和待办。

**[打开网页版](https://voiceminutes.icxl.net)** · [Web 部署](docs/web-deployment.md) · [iOS 构建与验收](docs/ios.md) · **[下载 Android 最新版](https://github.com/L-X-J/VoiceMinutes/releases/latest)** · [安装与使用](docs/guide.md) · [配置百炼](docs/key-guide.svg) · [模型与费用](docs/models-prices.md)

[录音到纪要的流程图与时序图](docs/recording-flow.md) · [旧版流程图（1.0.2）](https://github.com/L-X-J/VoiceMinutes/blob/f7522a9fe87d6a1961f72e8c052512128236822f/docs/recording-flow.md) · [隐私说明](docs/privacy.md) · [云端转写与发言人](docs/models.md) · [版本记录](CHANGELOG.md) · [验证记录](docs/verification.md)
</div>

| 会议库 | 现场录音 | AI 纪要 |
|---|---|---|
| ![会议库](docs/screens/home.png) | ![录音](docs/screens/recorder.png) | ![纪要](docs/screens/minutes.png) |

[更多界面预览](docs/screens/README.md)使用虚构数据渲染。移动端首次安装后会议库为空。

## 每日记录 · 手机长录音

在首页打开「每日记录」，确认同意后可锁屏录音。检测到人声才加密保存片段，记录时间和可选的大致位置。X-ASR 在本机自动转写，每晚 21:00 提取重点和可能的待办。应用被挂起时下次打开补做。[使用说明与限制](docs/daily-journal.md)

## Android 与 iOS 离线转写

首次使用时请联网下载模型。首页只推荐一次，跳过后可在「设置 → 离线转写模型」下载，也可在会议详情选择「下载并转写」。两份压缩包共 204.2 MB，安装后约 279.1 MB，首次准备建议留出至少 551 MB。默认仅使用 Wi-Fi，移动网络需本次确认。支持后台下载，安装若被系统暂停，回到应用后继续。升级后若没有独立安装的模型，需要重新下载。

在会议详情选择「离线转写 · 无需密钥」，[VoxWeave](https://github.com/L-X-J/VoxWeave) 在本机使用 Nemotron 3 INT8 和 X-ASR INT8 生成带时间戳的逐字稿。无需转写费，准确率可能低于在线转写。核对发言人和逐字稿后，选择云端生成纪要并确认才会发送文字。下载不会更改在线处理设置。只想在本机处理时，请在录音或导入前关闭「自动转写与生成纪要」。详见[操作指南](docs/guide.md#离线转写)和[模型许可与来源](assets/offline_asr)。iOS 最低版本为 15.1。

## 1.1.2+11 · 桌面修订、导出与用量明细

在会议里点「对话修订」，一边读原稿一边给出修改意见。确认应用前可以核对每轮草稿。点「导出与分享」，切换格式和内容时右侧会同步更新预览。手机继续使用全屏操作。

![桌面修订窗口](docs/screens/1.1.2/markdown-revision.png)

- **查看费用**。在会议详情点「用量与费用」查看每次调用。实际用量、参考费用和服务商扣费分开标注，未知金额不计入合计。历史按当时单价保留。[计算说明](docs/models-prices.md)
- **第一次使用**。网页版增加四步引导，演示会议可保留或确认清除。首次成功生成正式会议纪要后，可从提示直接进入「纪要设置」。
- **下载客户端**。网页版顶部可以获取 GitHub 最新正式版 Android 安装包。在「关于声笺」查看开发者、仓库、发布和问题反馈。

[图文操作指南](docs/guide.md) · [界面截图](docs/screens/README.md) · [开发与验收](docs/release-1.1.2-progress.md)

## Markdown 会议纪要

每场会议使用一份 Markdown 纪要。可以直接手写，也可以在「设置 → 纪要设置」里指定周报、访谈报告等格式。云端生成时，所选文字服务会收到提示词、发言人显示名、时间和逐字稿。已有完整逐字稿时无需重新上传录音。

在 Apple 智能已就绪的 iOS 26 及以上设备上，打开已转写会议，选择[本机生成纪要](docs/guide.md#ios-本机生成纪要)。无需密钥，文字留在设备上。草稿可先预览和编辑，保存时才替换旧稿。自动处理和对话修订仍使用云端。

- 在纪要区阅读、展开、复制或编辑源码。对话修订先预览，确认后才应用。历史版本可找回最近十次替换前的内容。
- 旧版结构化纪要在本机转为 Markdown。已有 Markdown 正文时，转换结果放入历史版本。
- 打开「导出与分享」可直接保存 MD 原文，也可附上会议信息、笔记和逐字稿，或选择 TXT、PDF 和 Word。

[查看操作步骤](docs/guide.md#自定义-markdown-纪要) · [升级与数据迁移](docs/data-migration.md)

## 1.1.0 · 在电脑和手机上使用声笺

Android、iOS 和 Web 从同一份 Flutter 工程启动。网页版现已上线，手机可直接安装 Android 签名包，iOS 提供可编译工程。各平台验收情况见[迁移进度](docs/migration-progress.md)。

![声笺桌面版的会议库、逐字稿、纪要及回听（1.1 版）](docs/screens/1.1/desktop.png)

- **浏览会议**。在桌面浏览器拖入文件，拖动分隔条或折叠会议库，点击逐字稿中的发言回听原话。窄窗口自动改为双栏或单页。首次使用可用五场合成示例体验。
- **本机运行**。安装 Flutter 3.50.3 和 Node.js 24，在根目录运行下列命令，访问 <http://127.0.0.1:8788>。只调试 Flutter 界面也可以用 `flutter run -d chrome`，此时没有 Pages 代理。
- **隐私与迁移**。浏览器会议保存在同源 IndexedDB，文本加密，录音默认加密。API Key 只在当前页面内存中。旧站数据原样保留，切换域名、换浏览器或清理数据前请验证加密备份。关闭页面可能中断任务。详见[数据迁移](docs/data-migration.md)与[云端请求边界](docs/web-ai.md)。
- **发布**。推送到 `main` 并修改 `pubspec.yaml` 的版本名或构建号时，[Android + Cloudflare Pages](https://github.com/L-X-J/VoiceMinutes/actions/workflows/android-release.yml) 同时构建签名 Android 包和 Flutter Web。检查通过后将 Web 与 Functions 部署到[生产域名](https://voiceminutes.icxl.net)。详见[配置和手动发布](docs/web-deployment.md)。

```sh
flutter pub get --enforce-lockfile
npm ci --ignore-scripts
npm run build:pages
npm run preview:pages
```

[架构和平台对照表](docs/architecture.md) · [平台插件](docs/platform-plugins.md) · [长录音实测](docs/audio-benchmarks.md) · [文件和备份](docs/web-files.md)

## 1.0.6 转写完成就能改发言人

手机端在整场转写完成后显示「核对发言人」。生成纪要时如需改名、合并发言人、修改发言归属、校订或拆分原文，可以确认暂停，改完后点「继续生成纪要」，无需重复上传和转写。[查看操作步骤](docs/guide.md#五核对和合并发言人)

## 1.0.5 新功能

| 纪要服务 | 对话修订 | 导出预览 |
|---|---|---|
| ![选择 DeepSeek 和思考强度](docs/screens/text-service.png) | ![修订草稿](docs/screens/revision.png) | ![导出内容预览](docs/screens/export-preview.png) |

- 长录音仍由北京百炼整场转写。纪要可用百炼的千问和 DeepSeek，也可接入 DeepSeek 官方或自定义 OpenAI 兼容 HTTPS 节点。不同服务的密钥分别保存。更改模型、地址或思考强度后请核对费用并按需重新开启自动处理。
- 在本机编辑 Markdown 源码并预览。使用「对话修订」可以多轮提出要求，对照修改前后的内容，确认才会覆盖。重新生成会替换手工修改，请提前备份。
- 导出前分别选择正文和附加信息。未勾选的内容继续保存在原会议。PDF 和 DOCX 是内容预览，最终分页以实际文件为准。
- 立即录音不足一分钟时，结束后可选保存、仅本机存档或放弃。没有检测到明显人声时不会自动上传，可以先回听。
- 新增启动页、引导和切换动画。可在「设置 → 新手引导」重看。

## 在 Android 上从一段录音开始

**不用注册。** Android 8.0 及以上可直接录音、导入、标记和回听。即使没有 API Key 也能在本地使用这些功能。开始前，请告知所有参会人并取得相应授权。需要锁屏录音时，从打开的应用开始录制并允许录音通知。部分手机的省电机制、来电、系统强制停止或存储耗尽可能中断录音。

- 点「立即录音」开始。切到其他应用时，麦克风前台服务继续采集，可通过通知控制。标记重点后，回听时可直接定位。
- 点「上传录音」选文件，或从其他应用分享给声笺。支持设备解码器可读取的 WAV、M4A、MP3、AAC、FLAC。导入时先在本机解码、转换并保存副本。进度区显示当前步骤和耗时，能读取总时长时还会显示百分比。可取消导入，原文件保留。
- 首页和设置中的「本机录音加密」默认开启。关闭并确认后，后续录音和导入的音频副本以明文 PCM 保存在应用私有目录。更改开关不改写已有录音。接收其他应用分享的音频时，可单独选择「本次导入加密」。
- 在「设置 → 阿里云百炼」填入北京地域的 API Key。默认使用公共域名，账号如需专属接入点，可填写同一业务空间的 ID。无需另配对象存储。
- 在「设置 → 模型与费用」分别选择语音识别和文字纪要模型，查看每分钟人民币估算。更换纪要模型时，确认后声笺用内置短文本验证短句复述，验证通过后再保存。另可在密钥页用内置 1.89 秒示例音频和固定短句分别测试语音和文字模型。两项测试都可能计费，均不发送会议内容。
- 默认用 `qwen-audio-3.1-asr-flash-filetrans` 和 `qwen-plus`。新会议整段转写，一个任务完成转写与发言人标注，最长 2 小时。确认处理后，声笺使用同一把百炼 Key 将单声道录音上传到百炼临时存储，无需另配 OSS。另有两款短录音模型，时长上限分别为 10 分钟和 5 分钟。
- Android 上使用 Filetrans 转写 5 至 120 分钟的录音时，默认「压缩后上传 AAC」，每小时约 22 MB。「直接上传 WAV」无需等待压缩，每小时约 115.2 MB，慢网下可能更耗时。可在确认处理时单独选择，或在「设置 → 长录音压缩上传」修改默认方式。不足 5 分钟时直接上传 WAV。
- 各云服务使用自己的账号分别结算。开启自动处理后，后续录音可能直接上传并计费。Android 导入和云处理支持切换应用或锁屏，系统强停或省电限制仍可能中断任务。重开会议后可凭已保存的任务编号继续查询。转写结果链接有效期为 24 小时，请及时取回。
- 点击逐字稿中的发言回听原音，手动修改逐字稿后可重新生成。AI 可能混淆多人重叠发言、金额、否定词和任务归属，重要结论请核实。
- 在「发言人」页按时间回听。确认多个标签代表同一人后，可手动合并并设置姓名。改名和合并仅影响本次会议，声笺不会自动在其他会议套用姓名。
- 导出 DOCX、PDF、Markdown、TXT 和 SRT。导出的文件不再受应用本地加密保护。

## 安装与更新

在[网页版](https://voiceminutes.icxl.net)顶部点击「客户端下载」，或从 [GitHub Release](https://github.com/L-X-J/VoiceMinutes/releases/latest) 下载签名 APK。较新的手机优先选 ARM64，其他设备或不确定时选通用版。升级前建议创建加密备份，保留旧版直接覆盖安装。

**[1.1.2（构建号 11）](https://github.com/L-X-J/VoiceMinutes/releases/tag/v1.1.2)** 沿用之前的 Android 签名。可下载 [ARM64](https://github.com/L-X-J/VoiceMinutes/releases/download/v1.1.2/VoiceMinutes-1.1.2-arm64.apk) 或 [通用版](https://github.com/L-X-J/VoiceMinutes/releases/download/v1.1.2/VoiceMinutes-1.1.2.apk)。

[1.0.3（构建号 5）](https://github.com/L-X-J/VoiceMinutes/releases/tag/v1.0.3) 改进了常见 48 kHz 双声道 AAC-LC 录音的导入，减少了压缩时在 Flutter 和 Android 之间复制的音频数据。长逐字稿分批处理，每批最多 3,600 字符、72 句，再按时间顺序核对原文并汇总。详见[上传和纪要处理说明](docs/models.md)。

若升级前选择的模型已不在内置兼容清单中，声笺会改用相应默认模型并关闭自动处理。请核对模型、权限和费用后再按需开启。

从 1.0.1 起，Android 版默认在启动时向 GitHub 查询最新正式版，在设备上比较版本号。可在设置中关闭自动检查或手动检查更新。安装由你确认。

**从 1.0.0 升级**时，请先从发布页手动下载安装。原先开启的自动转写会暂停。请核对新模型、授权和价格，再按需重新开启。新版清除旧版在本机保存的声音识别模板，恢复旧备份时也会忽略这些模板。

## 工程

Flutter 3.50.3 / Dart 3.14.3，Android 包名和 Apple Bundle ID 均为 `net.icxl.app.voiceminutes`。提供 Android 签名 APK。iOS 15+ 已接入录音、导入、回听和备份，详见 [Xcode 构建与签名说明](docs/ios.md)。macOS 和 Windows 仅有工程和品牌资源。

| 组件 | 实现 |
|---|---|
| 页面与状态 | Material UI、Riverpod，界面参考 Screenbench 0.2.7 Pure AI Native |
| Web | Flutter、IndexedDB、Web Crypto、AudioWorklet、WebCodecs，按需使用 Cloudflare Pages Functions |
| Android 音频 | Kotlin、Android NDK、AudioRecord、AudioTrack、MediaExtractor、MediaCodec 与系统文件选择器 |
| iOS 音频 | Swift、AVAudioEngine、AVAudioConverter、系统文件选择器与 Keychain |
| 发言人区分 | 移动端可选本机分人和转写，云端由百炼整段转写并返回时间戳和匿名发言人标签，本机保存本场手动标注 |
| 云端 | 北京百炼，默认 `qwen-audio-3.1-asr-flash-filetrans` 和 `qwen-plus`，支持切换兼容模型 |
| 会议纪要 | 按自定义系统提示词生成 Markdown，支持流式预览、长文本分段汇总和断点续接 |
| 隐私 | Drift + SQLite 记录级 AES-GCM、默认开启的音频分块加密、Android Keystore 或 iOS Keychain、密码加密备份 |

### 本地开发

安装 Flutter 3.50.3、JDK 21、Android SDK 34–36、Build Tools 36、NDK 28.2.13676358、CMake 3.22.1。按 Android SDK 工具提示配置适用的许可。请勿使用生产签名进行普通调试。

```sh
flutter pub get --enforce-lockfile
python3 tool/prepare_offline_asr.py
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --target-platform android-arm64
(cd android && ./gradlew :app:testDebugUnitTest)
```

普通测试不请求百炼。真实云端测试需要北京地域的授权密钥和已获同意的音频，可能产生费用。详见[模型说明](docs/models.md)。界面截图可由 tool/preview_test.dart 重建。

### 发布构建

新发行者使用自己的 RSA 密钥，文件格式为 PKCS12，别名为 voiceminutes，私钥与密钥库共用密码。原发行者更新应用必须使用同一签名，并递增 pubspec.yaml 的构建号。不要将签名材料、口令文件或云服务凭据放入版本库。请用安全渠道分别备份密钥库和口令。

```sh
export VM_KEYSTORE=/secure/VoiceMinutes.p12
export VM_PASSWORD_FILE=/secure/password.txt
export ANDROID_HOME=/path/to/android-sdk
bash tool/release.sh
```

本机脚本和 [Android + Cloudflare Pages](https://github.com/L-X-J/VoiceMinutes/actions/workflows/android-release.yml) 都会生成通用 APK、ARM64 APK、Google Play AAB 和校验和。把 `pubspec.yaml` 的 `version` 从 `1.1.2+12` 改为 `1.1.2+13` 并推送到原仓库 `main` 就会触发正式构建。应用从 Flutter 读取版本信息，无需再同步修改 Dart 代码。版本未变时跳过打包和部署。

签名包保存在同一次运行的 `VoiceMinutes-signed` 中 7 天。PR 和手动 `checks` 只做检查和调试构建。手动 `release` 会重新打包并部署 Pages。GitHub Release 和 Google Play 仍由发行者手动发布。详见[签名和验收步骤](docs/android-distribution.md)。Android 商店上架还需发行方完成政策审核、隐私披露、设备兼容性和真实计费验证。

## 许可

原创部分版权归 L-X-J 及相应贡献者所有，适用 [Sustainable Use License 1.0](LICENSE)。允许个人和企业内部免费使用、修改。对外提供或分发须免费且出于非商业目的，修改版本须显著标示。未经另行授权，不得销售 APK、付费托管或收费转售改版。本项目为源码公开软件，因使用目的与分发限制，不属于 OSI 定义的开源软件。第三方组件及字体保留各自许可，百炼模型受相应云服务条款约束。请同时阅读[贡献指南](CONTRIBUTING.md)。
