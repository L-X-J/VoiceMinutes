<div align="center">
<img src="assets/branding/icon-rounded.png" width="90" alt="声笺应用图标" />

# 声笺 · VoiceMinutes

录下讨论，回听证据，把决议和待办整理到一起。

[安装与使用](docs/guide.md) · [配置百炼](docs/key-guide.svg) · [隐私说明](docs/privacy.md) · [模型许可](docs/models.md) · [版本记录](CHANGELOG.md) · [验证记录](docs/verification.md)
</div>

| 会议库 | 现场录音 | AI 纪要 |
|---|---|---|
| ![会议库](docs/screens/home.png) | ![录音](docs/screens/recorder.png) | ![纪要](docs/screens/minutes.png) |

[更多界面预览](docs/screens/README.md)使用虚构数据渲染。安装后会议库为空。

## 从一段录音开始

**不用注册。** Android 8.0 及以上可直接录音、导入、标记和回听。即使没有 API Key 也能在本地使用这些功能。开始前，请告知所有参会人并取得相应授权。需要锁屏录音时，从打开的应用开始录制并允许录音通知。部分手机的省电机制、来电、系统强制停止或存储耗尽可能中断录音。

- 点「立即录音」开始。切到其他应用时，麦克风前台服务继续采集，可通过通知控制。标记重点后，回听时可直接定位。
- 点「上传录音」选择已有文件，或从其他应用分享给声笺。支持设备解码器可读取的 WAV、M4A、MP3、AAC、FLAC。导入时生成本机加密音频副本。
- 在设置里填入北京地域的阿里云百炼 API Key。默认使用公共域名。账号如需要专属接入点，可在高级选项填写同一业务空间的 ID。请先进行短句测试，两次模型调用可能计费。
- 确认云处理后，语音片段和文本会传给百炼，费用由自己的账号承担。可选择开启自动处理。无需配置对象存储。长任务建议保持页面打开，若进程中断，请从会议详情继续。
- 每条纪要依据原文编号回听，手动修改逐字稿后可重新生成。AI 可能混淆多人重叠发言、金额、否定词和任务归属，重要结论请核实。
- 可以为发言人改名。只有征得当事人单独同意后才使用「记住声音」。跨会议匹配限当前设备及主动恢复的加密备份，支持撤回删除。
- 导出 DOCX、PDF、Markdown、TXT 和 SRT。导出的文件不再受应用本地加密保护。

## 工程

Flutter 3.50.3 / Dart 3.14.3，Android 包名和 Apple Bundle ID 均为 `net.icxl.app.voiceminutes`。首次交付以 Android 为目标。iOS、macOS、Windows 有工程和品牌资源，尚未接入对应原生录音、导入与备份实现。

| 组件 | 实现 |
|---|---|
| 页面与状态 | Material UI、Riverpod，界面参考 Screenbench 0.2.7 Pure AI Native |
| Android 音频 | Kotlin AudioRecord、AudioTrack、MediaExtractor、MediaCodec 与系统文件选择器 |
| 分段和声纹 | sherpa-onnx、pyannote segmentation、CAM++，模型在安装包内 |
| 云端 | 北京百炼 Qwen3-ASR-Flash、Qwen-Plus，固定域名 HTTPS |
| 多智能体 | ADK Dart，纠错后并行提取决议及待办，核查证据，按阶段持久化 |
| 隐私 | Drift + SQLite 记录级 AES-GCM、音频分块加密、Android Keystore、密码加密备份 |

### 本地开发

安装 Flutter 3.50.3、JDK 21、Android SDK 34–36、Build Tools 36、NDK 28.2.13676358、CMake 3.22.1。按 Android SDK 工具提示配置适用的许可。请勿使用生产签名进行普通调试。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --target-platform android-arm64
(cd android && ./gradlew :app:testDebugUnitTest)
```

普通测试不请求百炼。真实本地模型测试需要额外的音频样本，见[模型说明](docs/models.md)。界面截图可由 tool/preview_test.dart 重建。

### 发布构建

新发行者使用自己的 RSA 密钥，文件格式为 PKCS12，别名为 voiceminutes，私钥与密钥库共用密码。原发行者更新应用必须使用同一签名，并递增 pubspec.yaml 的构建号。不要将签名材料、口令文件或云服务凭据放入版本库。请用安全渠道分别备份密钥库和口令。

```sh
export VM_KEYSTORE=/secure/VoiceMinutes.p12
export VM_PASSWORD_FILE=/secure/password.txt
export ANDROID_HOME=/path/to/android-sdk
bash tool/release.sh
```

脚本输出通用 APK、ARM64 APK、AAB 和校验和。CI 仅编译调试包及执行测试，不接触正式签名。Android 商店上架还需发行方完成政策审核、隐私披露、设备兼容性和真实计费验证。

## 许可

原创部分版权归 L-X-J 及相应贡献者所有，适用 [Sustainable Use License 1.0](LICENSE)。允许个人和企业内部免费使用、修改。对外提供或分发须免费且出于非商业目的，修改版本须显著标示。未经另行授权，不得销售 APK、付费托管或收费转售改版。本项目为源码公开软件，因使用目的与分发限制，不属于 OSI 定义的开源软件。第三方组件、模型及字体保留各自许可。请同时阅读[贡献指南](CONTRIBUTING.md)。
