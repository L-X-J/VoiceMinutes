# Android 正式签名

调试包与签名包使用同一份[离线模型清单](architecture.md#移动端离线模型)，优先从 Cloudflare R2 下载，失败时自动切换到 GitHub。通用 APK、ARM64 APK 和 AAB 均检查原生推理库、清单、声明和大模型排除情况。升级检查会跳过一次离线模型推荐，再冷启动确认不重复提示和原会议保留。

[Android + Cloudflare Pages](../.github/workflows/android-release.yml) 在原仓库 `main` 推送涉及 `pubspec.yaml` 时，比较整次推送前后的完整 `version`。版本名或 `+` 后的构建号有变化就正式打包，只有依赖或注释变化时跳过。PR 和手动 `checks` 保留调试包、原生测试和 Web 检查，不签名或部署。手动 `checks` 还会运行 Android 模拟器截图。

如需本机打包，在受信任的环境运行 `tool/release.sh`。本机与 Actions 都要求原版密钥库，无法从 APK 或公开证书恢复私钥。

1. 若使用 Actions，在原仓库设置受保护的 `android-release` Environment，限定 main，并由发行负责人审核运行和所选提交。仅在该环境配置 `VM_KEYSTORE_BASE64` 与 `VM_KEYSTORE_PASSWORD`，分别是原 PKCS12 的 Base64 和密钥库密码。别名为 `voiceminutes`。Base64 不提供加密，不应存进普通变量或粘贴到日志。若组织禁止托管签名文件，保留现有本机签名方式。
2. 如需重打当前版本，在 `main` 上手动选择 `release`。它与版本变更推送执行同一流程，检查通过后会[部署 Pages](web-deployment.md#发布和回退)。签名任务先比对[已发布版本的证书 SHA-256](verification.md)，再生成通用 APK、ARM64 APK、AAB 和 SHA256SUMS。两份 APK 的包名都必须为 `net.icxl.app.voiceminutes`，版本名和构建号须与 `pubspec.yaml` 一致。密钥与密码存于 runner 临时目录，构建结束删除。
3. 从运行摘要下载 `VoiceMinutes-signed`，解压后执行 `sha256sum -c SHA256SUMS`。用 `VoiceMinutes-<版本号>.aab` 提交 Google Play，用 APK 在已有安装的设备上验证覆盖升级、录音、旧数据和备份恢复。工作流没有写入 GitHub Release 的权限。

签名任务完成后，独立的 upgrade 任务会下载 [1.1.1 通用版](https://github.com/L-X-J/VoiceMinutes/releases/download/v1.1.1/VoiceMinutes-1.1.1.apk)，核对下列 SHA-256，并用 `apksigner` 逐一比对两份新 APK 与旧包的发行证书。

- 上一版通用 APK 的 SHA-256 为 `7ad71c3dc0b44a908e8c8bb9adc39093bbfc20d147d49ce46b59aef2a1b71f34`。
- 发行证书的 SHA-256 为 `7513824df008577bad47056cad7eca5048652e8fad29bb1f14707a11d5f15dd9`。

[覆盖安装脚本](../tool/android_upgrade.py)要求使用全新的 API 35 模拟器。先安装 1.1.1+10 通用版，跳过引导，经系统文件选择器将合成音频 `web/demo/demo1.mp3` 以 `vmcheck.mp3` 为文件名加密导入。核对标题后用 `adb install -r` 安装新版通用 APK，不清理应用数据。脚本检查两次安装的版本，重开后直接进入首页并能看到原会议标题才会保存升级截图。此任务没有签名环境权限。验签与升级固定使用 Java 21 和 Android Build Tools 36.0.0。实体设备上的录音与历史会议需单独验证。

## 将构建产物附加到发行草稿

发布者可用 [Release 附件工作流](../.github/workflows/release-assets.yml)。先在 GitHub 创建空白草稿，标签为 `v` 加版本名，目标为完整的 `main` 提交 SHA。只改构建号时标签不变，工作流不会覆盖已发布的同名版本。

选择 `main`，填写草稿的数字 ID（`release_id`）和同一提交的正式构建运行 ID（`build_run`）。工作流从这一次运行下载 Android 和 Web 产物，核对 Android 原生检查、签名、覆盖升级、Web 双构建和部署结果，再单独核对该提交的 iOS 模拟器工作流。仅在 1.1.2+11 的模拟器启动、排队或运行环境异常时，发布者审阅异常后可显式勾选 `defer_ios`，保留待核验记录并继续打包。已报告的 iOS 编译或标识错误仍会阻止打包。

打包任务核对来源、版本及校验和，将通用 APK、ARM64 APK 和 Google Play AAB 一起放入发行包，再加入静态包、源码包、离线指南及 `SHA256SUMS`。只有最后的上传任务取得仓库内容写权限。它核对草稿仍为空且目标匹配，上传后复核七个附件的 SHA-256。工作流不会自动发布 Release 或上传到 Google Play。发布 GitHub Release 不会重复部署 Pages。
