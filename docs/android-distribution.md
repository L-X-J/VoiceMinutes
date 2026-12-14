# Android 正式签名

原有 [Android CI](../.github/workflows/check.yml) 保持调试构建和原生测试。发行者可继续在受信任的本机运行 `tool/release.sh`，或从 [独立手动工作流](../.github/workflows/android-release.yml) 构建正式包。两者都要求原版密钥库，无法从 APK 或公开证书恢复私钥。

1. 若使用 Actions，在原仓库设置受保护的 `android-release` Environment，限定 main，并由发行负责人审核运行和所选提交。仅在该环境配置 `VM_KEYSTORE_BASE64` 与 `VM_KEYSTORE_PASSWORD`，分别是原 PKCS12 的 Base64 和密钥库密码。别名为 `voiceminutes`。Base64 不提供加密，不应存进普通变量或粘贴到日志。若组织禁止托管签名文件，保留现有本机签名方式。
2. 手动运行时选择 main。工作流会比对[已发布版本的证书 SHA-256](verification.md)，再用已有的发布脚本生成通用 APK、ARM64 APK、AAB 和 SHA256SUMS。两份 APK 都要通过包名、版本名和构建号检查。1.1.1 的包名仍为 `net.icxl.app.voiceminutes`，两种 APK 的版本号均为 10。密钥与密码存于 runner 临时目录，构建结束删除。工作流生成校验和并验证两份 APK 的签名证书，只上传这些发行文件。
3. 从对应提交下载构建产物，执行 `sha256sum -c SHA256SUMS`，并在已有安装的设备上验证覆盖升级、录音、旧数据和备份恢复。发行负责人确认后，将该提交的产物附到相同提交的 Release。手动签名工作流没有写入 Release 的权限。

签名任务完成后，独立的 upgrade 任务会下载 [1.1.0 通用版](https://github.com/L-X-J/VoiceMinutes/releases/download/v1.1.0/VoiceMinutes-1.1.0.apk)，核对下列 SHA-256，并用 `apksigner` 逐一比对两份新 APK 与旧包的发行证书。

- 上一版通用 APK 的 SHA-256 为 `a51d26218b460c28dd7e1a8e9cbf6a09e29b2d0d7122c32808706f886171de51`。
- 发行证书的 SHA-256 为 `7513824df008577bad47056cad7eca5048652e8fad29bb1f14707a11d5f15dd9`。

[覆盖安装脚本](../tool/android_upgrade.py)要求使用全新的 API 35 模拟器。先安装 1.1.0+9 通用版，完成引导，再用 `adb install -r` 安装新版通用 APK，不清理应用数据。脚本检查两次安装的版本，重开后直接进入会议库才会保存截图。此任务没有签名环境权限，只验证同签名升级和引导设置保留。实体设备上的录音与历史会议需单独验证。

## 将构建产物附加到发行草稿

发布者可用 [Release 附件工作流](../.github/workflows/release-assets.yml)。先在 GitHub 创建空白草稿，标签使用 pubspec 中的版本并加 v 前缀，目标为完整的 main 提交 SHA。选择 main 运行工作流，填入草稿的数字 ID、该提交成功的手动签名运行 ID，以及该提交的 Pages 构建运行 ID。优先使用 main 推送生成的 Web 产物，避免提前部署。已成功的 main 手动部署也可作为来源。打包前还会检查同一提交已通过 Android 原生和 iOS 模拟器工作流。打包任务核对来源、版本及校验和，生成通用与 ARM64 APK、静态包、源码包、离线指南及 SHA256SUMS。只有最后的上传任务取得仓库内容写权限。它核对草稿仍为空且目标匹配，上传后复核六个附件的 SHA-256，不能自动发布。请核对结果后再公开 Release，并检查其触发的生产部署。
