<div align="center">
<img src="assets/branding/icon-rounded.png" width="90" alt="声笺应用图标" />

# 声笺 · VoiceMinutes

录下讨论，回听证据，把决议和待办整理到一起。

**[网页版使用与部署](webapp/README.md)** · [iOS 构建与验收](docs/ios.md) · **[下载 Android 最新版](https://github.com/L-X-J/VoiceMinutes/releases/latest)** · [安装与使用](docs/guide.md) · [配置百炼](docs/key-guide.svg) · [模型与费用](docs/models-prices.md)

[录音到纪要的流程图与时序图](docs/recording-flow.md) · [旧版流程图（1.0.2）](https://github.com/L-X-J/VoiceMinutes/blob/f7522a9fe87d6a1961f72e8c052512128236822f/docs/recording-flow.md) · [隐私说明](docs/privacy.md) · [云端转写与发言人](docs/models.md) · [版本记录](CHANGELOG.md) · [验证记录](docs/verification.md)
</div>

| 会议库 | 现场录音 | AI 纪要 |
|---|---|---|
| ![会议库](docs/screens/home.png) | ![录音](docs/screens/recorder.png) | ![纪要](docs/screens/minutes.png) |

[更多界面预览](docs/screens/README.md)使用虚构数据渲染。安装后会议库为空。

## 在电脑上使用声笺

网页版面向桌面浏览器，支持现场录音、拖入音频、搜索会议、编辑发言人和导出记录。逐字稿与纪要并排显示，拖动分隔条可调整宽度。点决议或待办旁的时间戳即可回听原话。首次打开可用五场合成语音示例体验。

- **本机运行**。安装 Node.js 24，在仓库根目录运行 `cd webapp && npm ci --ignore-scripts && npm run dev`，然后打开 <http://127.0.0.1:4173>。
- **网页发布**。生产域名为 [voiceminutes.icxl.net](https://voiceminutes.icxl.net)，首次部署及证书激活后可访问。[GitHub Actions](https://github.com/L-X-J/VoiceMinutes/actions/workflows/cloudflare-pages.yml) 在 Release 发布时构建对应提交，部署到 Cloudflare Pages 并验证站点。详见[配置与验证步骤](webapp/README.md#cloudflare-pages-与-github-release)。
- **隐私与限制**。网页端录音和文本保存在当前浏览器，未额外加密，与手机 App 不同步。确认云端处理后，线上版经 Cloudflare Pages 函数向北京百炼转发密钥及必要内容，本机版由本地服务转发。锁屏或关闭网页可能中断录音，请及时导出重要记录。

## 1.0.6 转写完成就能改发言人

手机端在整场转写完成后显示「核对发言人」。改名时纪要继续生成。若需要合并发言人、修改发言归属、校订或拆分原文，可以确认暂停，改完后点「继续生成纪要」，无需重复上传和转写。[查看操作步骤](docs/guide.md#五核对和合并发言人)

## 1.0.5 新功能

| 纪要服务 | 对话修订 | 导出预览 |
|---|---|---|
| ![选择 DeepSeek 和思考强度](docs/screens/text-service.png) | ![修订草稿](docs/screens/revision.png) | ![导出内容预览](docs/screens/export-preview.png) |

- 长录音仍由北京百炼整场转写。纪要可用百炼的千问和 DeepSeek，也可接入 DeepSeek 官方或自定义 OpenAI 兼容 HTTPS 节点。不同服务的密钥分别保存。更改模型、地址或思考强度后请核对费用并按需重新开启自动处理。
- 本机可以增删改纪要和调整引用。使用「对话修订」可以多轮提出要求，对照修改前后的内容，确认才会覆盖。重新生成会替换手工修改，请提前备份。
- 导出前分别选择正文和附加信息。未勾选的内容继续保存在原会议。PDF 和 DOCX 是内容预览，最终分页以实际文件为准。
- 立即录音不足一分钟时，结束后可选保存、仅本机存档或放弃。没有检测到明显人声时不会自动上传，可以先回听。
- 新增启动页、引导和切换动画。可在「设置 → 新手引导」重看。

## 在 Android 上从一段录音开始

**不用注册。** Android 8.0 及以上可直接录音、导入、标记和回听。即使没有 API Key 也能在本地使用这些功能。开始前，请告知所有参会人并取得相应授权。需要锁屏录音时，从打开的应用开始录制并允许录音通知。部分手机的省电机制、来电、系统强制停止或存储耗尽可能中断录音。

- 点「立即录音」开始。切到其他应用时，麦克风前台服务继续采集，可通过通知控制。标记重点后，回听时可直接定位。
- 点「上传录音」选文件，或从其他应用分享给声笺。支持设备解码器可读取的 WAV、M4A、MP3、AAC、FLAC。导入时先在本机解码、转换并保存副本。进度区显示当前步骤和耗时，能读取总时长时还会显示百分比。可取消导入，原文件保留。
- 首页和设置中的「本机录音加密」默认开启。关闭并确认后，后续录音和导入的音频副本以明文 PCM 保存在应用私有目录。更改开关不改写已有录音。接收其他应用分享的音频时，可单独选择「本次导入加密」。
- 在「设置 → 阿里云百炼」填入北京地域的 API Key。默认使用公共域名，账号如需专属接入点，可填写同一业务空间的 ID。无需另配对象存储。
- 在「设置 → 模型与费用」分别选择语音识别和文字纪要模型，查看每分钟人民币估算。更换纪要模型时，确认后声笺用内置短文本验证输出格式及原文引用，验证通过后再保存。另可在密钥页用内置 1.89 秒示例音频和固定短句分别测试语音和文字模型。两项测试都可能计费，均不发送会议内容。
- 默认用 `qwen-audio-3.1-asr-flash-filetrans` 和 `qwen-plus`。新会议整段转写，一个任务完成转写与发言人标注，最长 2 小时。确认处理后，声笺使用同一把百炼 Key 将单声道录音上传到百炼临时存储，无需另配 OSS。另有两款短录音模型，时长上限分别为 10 分钟和 5 分钟。
- Android 上使用 Filetrans 转写 5 至 120 分钟的录音时，默认「压缩后上传 AAC」，每小时约 22 MB。「直接上传 WAV」无需等待压缩，每小时约 115.2 MB，慢网下可能更耗时。可在确认处理时单独选择，或在「设置 → 长录音压缩上传」修改默认方式。不足 5 分钟时直接上传 WAV。
- 各云服务使用自己的账号分别结算。开启自动处理后，后续录音可能直接上传并计费。Android 导入和云处理支持切换应用或锁屏，系统强停或省电限制仍可能中断任务。重开会议后可凭已保存的任务编号继续查询。转写结果链接有效期为 24 小时，请及时取回。
- 点击纪要中的时间引用回听原音，手动修改逐字稿后可重新生成。AI 可能混淆多人重叠发言、金额、否定词和任务归属，重要结论请核实。
- 在「发言人」页按时间回听。确认多个标签代表同一人后，可手动合并并设置姓名。改名和合并仅影响本次会议，声笺不会自动在其他会议套用姓名。
- 导出 DOCX、PDF、Markdown、TXT 和 SRT。导出的文件不再受应用本地加密保护。

## 安装与更新

从 [GitHub Release](https://github.com/L-X-J/VoiceMinutes/releases/latest) 下载签名 APK。较新的手机优先选 ARM64，其他设备或不确定时选通用版。升级前建议创建加密备份，保留旧版直接覆盖安装。

**[1.0.6（构建号 8）](https://github.com/L-X-J/VoiceMinutes/releases/tag/v1.0.6)** 沿用之前的 Android 签名。

[1.0.3（构建号 5）](https://github.com/L-X-J/VoiceMinutes/releases/tag/v1.0.3) 改进了常见 48 kHz 双声道 AAC-LC 录音的导入，减少了压缩时在 Flutter 和 Android 之间复制的音频数据。长逐字稿分批处理，每批最多 3,600 字符、72 句，再按时间顺序核对原文并汇总。详见[上传和纪要处理说明](docs/models.md)。

若升级前选择的模型已不在内置兼容清单中，声笺会改用相应默认模型并关闭自动处理。请核对模型、权限和费用后再按需开启。

从 1.0.1 起，声笺默认在启动时向 GitHub 查询最新正式版，在设备上比较版本号。可在设置中关闭自动检查或手动检查更新。安装由你确认。

**从 1.0.0 升级**时，请先从发布页手动下载安装。原先开启的自动转写会暂停。请核对新模型、授权和价格，再按需重新开启。新版清除旧版在本机保存的声音识别模板，恢复旧备份时也会忽略这些模板。

## 工程

Flutter 3.50.3 / Dart 3.14.3，Android 包名和 Apple Bundle ID 均为 `net.icxl.app.voiceminutes`。提供 Android 签名 APK。iOS 15+ 已接入录音、导入、回听和备份，详见 [Xcode 构建与签名说明](docs/ios.md)。macOS 和 Windows 仅有工程和品牌资源。

| 组件 | 实现 |
|---|---|
| 页面与状态 | Material UI、Riverpod，界面参考 Screenbench 0.2.7 Pure AI Native |
| Web | React、Vite、IndexedDB、MediaRecorder、Web Audio，云端转发使用 Cloudflare Pages Functions |
| Android 音频 | Kotlin、Android NDK、AudioRecord、AudioTrack、MediaExtractor、MediaCodec 与系统文件选择器 |
| iOS 音频 | Swift、AVAudioEngine、AVAudioConverter、系统文件选择器与 Keychain |
| 发言人区分 | 百炼整段转写并返回时间戳和匿名发言人标签，本机保存本场手动标注 |
| 云端 | 北京百炼，默认 `qwen-audio-3.1-asr-flash-filetrans` 和 `qwen-plus`，支持切换兼容模型 |
| 多智能体 | ADK Dart 编排，按接口使用 JSON Schema 或 JSON Object，通过 SSE 接收，逐阶段校验并保存 |
| 隐私 | Drift + SQLite 记录级 AES-GCM、默认开启的音频分块加密、Android Keystore 或 iOS Keychain、密码加密备份 |

### 本地开发

安装 Flutter 3.50.3、JDK 21、Android SDK 34–36、Build Tools 36、NDK 28.2.13676358、CMake 3.22.1。按 Android SDK 工具提示配置适用的许可。请勿使用生产签名进行普通调试。

```sh
flutter pub get --enforce-lockfile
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

脚本输出通用 APK、ARM64 APK、AAB 和校验和。常规 Android CI 只测试和构建调试包。通过 [Android signed release](https://github.com/L-X-J/VoiceMinutes/actions/workflows/android-release.yml) 选择 `main` 并点 Run workflow 可手动打包。该任务从 `android-release` 环境读取 `VM_KEYSTORE_BASE64` 和 `VM_KEYSTORE_PASSWORD`，核对原始发行证书后构建。将该环境的部署分支限制为 `main`，仅在审核过的代码上运行。签名产物保存在 Actions 的 `VoiceMinutes-signed` 中 7 天，不自动发布 Release。Android 商店上架还需发行方完成政策审核、隐私披露、设备兼容性和真实计费验证。

## 许可

原创部分版权归 L-X-J 及相应贡献者所有，适用 [Sustainable Use License 1.0](LICENSE)。允许个人和企业内部免费使用、修改。对外提供或分发须免费且出于非商业目的，修改版本须显著标示。未经另行授权，不得销售 APK、付费托管或收费转售改版。本项目为源码公开软件，因使用目的与分发限制，不属于 OSI 定义的开源软件。第三方组件及字体保留各自许可，百炼模型受相应云服务条款约束。请同时阅读[贡献指南](CONTRIBUTING.md)。
