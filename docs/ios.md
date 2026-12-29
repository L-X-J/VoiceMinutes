# 声笺 iOS 构建与验收

工程支持 iOS 15.1 及以上的 iPhone 和 iPad。Runner 的 Bundle ID 为 `net.icxl.app.voiceminutes`。版本号和构建号取自 `pubspec.yaml`，Debug、Profile、Release 均使用自动签名。仓库不保存开发者团队编号、证书或描述文件。

## 在 macOS 上编译

本地 Flutter 版本以 [FVM 配置](../.fvmrc) 为准，CI 使用 Flutter 3.50.3。使用 Xcode 26 或更新版本和随附的 iOS SDK。首次使用 Xcode 时完成许可确认和 iOS Simulator 运行时安装。以下命令从仓库根目录执行。

```sh
flutter doctor -v
flutter pub get --enforce-lockfile
python3 tool/prepare_offline_asr.py --ios
flutter build ios --debug --simulator --no-pub
open ios/Runner.xcworkspace
```

模拟器需要 Xcode 的本地签名和应用专用 Keychain 权限。请勿对要执行的模拟器构建添加 `--no-codesign`，该选项会禁用签名并可能触发 -34018。对未签名真机架构只能做编译检查。

Flutter 通过 Swift Package Manager 生成 iOS 插件依赖。使用 Runner 方案，避免手动编辑 `Flutter/ephemeral` 或 `GeneratedPluginRegistrant`。普通构建只准备 ONNX Runtime 和模型声明。应用按[共享清单](architecture.md#移动端离线模型)优先从 Cloudflare R2 下载，失败时自动切换到 GitHub。

GitHub Actions 使用 `python3 tool/prepare_offline_asr.py --ios --stage build/asr-probe` 单独准备两份校验过的原包。`tool/check-ios-launch.sh` 检查应用标识之外的模型资源、运行库和扩展签名，安装后只在第一次启动前向模拟器数据容器放入原包。`tool/ios_launch_check.dart` 使用正式安装逻辑和合成短音频，两次启动都要生成带发言人编号的文字、保持用量记录为空并打开加密资料库。模拟器产物无法安装到 iPhone。

在 Xcode 中选择模拟器，执行 **Product → Test**。RunnerTests 包含跨分块读取、异常退出后可恢复的时长、篡改检测、立体声重采样、JVM 备份样本、错误口令和恢复后强制加密测试。若只需检查真机架构编译，可运行 `flutter build ios --release --no-codesign`。

## 真机与发布

### Xcode Cloud 与 TestFlight

在 Xcode 打开 `ios/Runner.xcworkspace`，为声笺选择 `Runner` 方案和 iOS Archive 操作，分发方式选 TestFlight 与 App Store。仅监听 `main` 分支根目录的 `pubspec.yaml`。文件筛选也会匹配依赖和注释变化。GitHub 上的 iOS 模拟器检查独立运行。

[克隆后脚本](../ios/ci_scripts/ci_post_clone.sh)按 `.fvmrc` 安装 Flutter，按锁文件恢复依赖，准备 iOS 版 ONNX Runtime 和本地 Swift 包。脚本只生成配置，归档与签名由 Xcode Cloud 执行。主应用和实时活动扩展共用云端团队及构建号。版本名仍取自 `pubspec.yaml`，构建号取自 `CI_BUILD_NUMBER`，不回写仓库。若手动上传过更高的构建号，先在 App Store Connect 的 Xcode Cloud 设置中调整下一构建号，避免重复。

上传后在 TestFlight 核对版本和处理状态。向测试组分发、填写出口合规信息和提交 App Store 审核均由发行者另行确认。

### 本机签名与验收

1. 在 Xcode 的 **Runner → Signing & Capabilities** 中选择有权签名此 Bundle ID 的 Apple Developer 团队。保留自动签名、应用专用钥匙串访问组和 Background Modes 中的 Audio 与 Background processing 选项。
   为 `OfflineModelWidget` 目标使用同一团队，核对 `net.icxl.app.voiceminutes.OfflineModelWidget` 的签名和嵌入。后台传输由 URLSession 管理。iOS 16.1 起按系统授权显示实时活动，低版本或关闭实时活动时仍可在应用内查看。真机需分别验证锁屏、灵动岛、点击返回和禁用后的下载。手动强退可能终止传输，重开应用后核对进度。
2. 在设备上启用开发者模式，选择已连接的设备并运行。要发布时，确认构建号递增，使用 **Product → Archive** 或 `flutter build ipa --release`，在 Organizer 中验证签名、描述文件与隐私报告。
3. 按实际启用的云端服务核对 App Store Connect 隐私说明。只有用户确认或开启自动处理后，音频或文字才会发送至相应服务。自定义局域网 HTTPS 纪要服务可能请求本地网络权限。工程保留系统默认的网络传输安全要求。
4. 应用使用 AES-GCM、PBKDF2 和 Dart 加密库。由发行者按发行地区核对加密出口合规信息，工程未预填豁免结论。

## Apple 智能本机纪要

Runner 最低版本保持 15.1。仅在 iOS 26 起调用 [SystemLanguageModel.default](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel)。以设备的模型状态和 [supportsLocale](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel/supportslocale(_:)) 结果为准，不按机型或地区硬编码。模型不可用时，仍可阅读原稿和手动编辑。

每次 [LanguageModelSession](https://developer.apple.com/documentation/foundationmodels/languagemodelsession) 只处理一段材料。按[上下文预算](https://developer.apple.com/documentation/foundationmodels/managing-the-context-window)为指令、会话格式和输出留出空间。使用 26.4 或更新 SDK 时读取 `contextSize`，旧 SDK 按 4096 token 估算。系统和 SDK 均支持 26.4 时用 `tokenCount(for:)` 计算指令和输入，旧版本保守估算。长稿处理和草稿预览仅在前台进行，退出后不保留未保存的分段结果。

模拟模型测试见 [local_minutes_test.dart](../test/local_minutes_test.dart)，原生可用性与取消测试见 [RunnerTests](../ios/RunnerTests/RunnerTests.swift)。还需在 Apple 智能已就绪的真机关闭网络，用合成中文短稿和长稿分别验证。短稿检查否定、明确指派和未指定负责人，长稿在末段撤销开头的提议并重复一项行动，核对最终正文的更正和去重。记录系统版本、分段数量、耗时和错误类型，不记录正文或提示词。

## 后台转写与云端纪要

在前台开始在线或离线转写、云端生成 Markdown 纪要后，查看会议详情中的后台提示。iOS 26 起，声笺向系统申请[持续后台任务](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados)。获准后由系统实时活动显示阶段、总进度和取消操作。转写后先核对发言人、离线转写都在逐字稿保存后结束，生成纪要仍需另行选择。

旧版系统或申请未获准时，声笺只使用 [UIKit 提供的有限后台时间](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)。iOS 16.1 起在允许时通过随应用嵌入的扩展显示实时活动。后台时间用完后，系统可能挂起应用。回到前台时，仍在内存中的工作可以继续。网络请求可能超时，系统也可能回收进程。已保存的云端任务编号可在会议详情继续查询，未完成的离线识别在进程终止后需要重新开始。

## 端上验收

| 操作 | 预期 |
| --- | --- |
| 首次录音分别拒绝、允许麦克风权限 | 拒绝后返回提示，允许后出现计时和波形。 |
| 锁屏、切换应用、接听电话、断开耳机 | 普通会议录音中断后手动继续。[每日记录](daily-journal.md)允许混音，系统允许后尝试自动恢复。验证「保持暂停」和结束录音可取消待执行的恢复，系统明确不建议恢复或媒体服务重置时需手动继续。 |
| 录音数秒后强制退出并重开 | 找回已落盘的两秒分块。最后尚未写入的不足两秒内容可能丢失。 |
| 选择本地或 iCloud 音频，通过“打开方式”传入录音，取消一次导入 | 打开外部文件先确认授权。原文件保持不变，取消后会议库无残留条目。 |
| 切换新录音加密，导入 WAV、M4A 和 MP3，拖动进度并切换倍速 | 加密标记与实际存储一致。导入由系统解码器支持，回听按原始时间轴定位。 |
| 在两台设备间交换 `.vmb` 备份，另试错误密码和截断文件 | 恢复的音频重新加密，损坏文件不覆盖原会议。应用会请求系统将会议库排除在自动备份之外，换机前应主动创建密码备份。 |
| 发起较长的导入 | 导入期间保持前台。iOS 文件转写使用 WAV。 |
| iOS 26 真机分别启动离线转写、在线转写及云端 Markdown 纪要生成，切换应用并锁屏超过一分钟 | 获准后能持续处理，系统实时活动显示阶段和进度，支持灵动岛的机型可展开查看。核对只有一个会议进度活动，结果落盘后结束。 |
| 在系统实时活动中取消，再回到原会议 | 停止本机处理，保留已保存的步骤。已有 Filetrans 编号时可继续查询，不自动重新提交。取消查询不保证云端停止计费。 |
| 旧系统或后台受限，另试禁用实时活动 | 有限时间耗尽时提示返回。重新打开后检查进度和已有结果。实时活动不可用时仍可在应用内处理。 |

钥匙串项目可能在卸载应用后保留。转让设备前，请在应用内移除已保存的 API Key，并按 Apple 的设备移交流程抹除数据。签名、硬件录音、长时间锁屏和实际云服务调用需分别验收。
