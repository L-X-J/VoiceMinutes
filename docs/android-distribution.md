# Android 正式签名

原有 [Android CI](../.github/workflows/check.yml) 保持调试构建和原生测试。发行者可继续在受信任的本机运行 `tool/release.sh`，或从 [独立手动工作流](../.github/workflows/android-release.yml) 构建正式包。两者都要求原版密钥库，无法从 APK 或公开证书恢复私钥。

1. 若使用 Actions，在原仓库设置受保护的 `android-release` Environment，限定 main，并由发行负责人审核运行和所选提交。仅在该环境配置 `VM_KEYSTORE_BASE64` 与 `VM_KEYSTORE_PASSWORD`，分别是原 PKCS12 的 Base64 和密钥库密码。别名为 `voiceminutes`。Base64 不提供加密，不应存进普通变量或粘贴到日志。若组织禁止托管签名文件，保留现有本机签名方式。
2. 手动运行时选择 main。工作流会比对[已发布版本的证书 SHA-256](verification.md)，再用已有的发布脚本生成通用 APK、ARM64 APK、AAB 和 SHA256SUMS。密钥与密码存于 runner 临时目录，构建结束删除。工作流生成校验和并验证两份 APK 的签名证书，只上传这些发行文件。
3. 从对应提交下载构建产物，执行 `sha256sum -c SHA256SUMS`，并在已有安装的设备上验证覆盖升级、录音、旧数据和备份恢复。发行负责人确认后，将该提交的产物附到相同提交的 Release。手动签名工作流没有写入 Release 的权限。

签名任务完成后，独立的 upgrade 任务在 API 35 模拟器上安装按 SHA-256 固定的 1.0.6 通用 APK，完成引导，再用新版通用 APK 覆盖安装。重新启动后直接进入会议库才能通过。此任务没有签名环境权限，只验证同签名升级和引导设置保留，实体设备上的录音与历史会议需单独验证。

## 将构建产物附加到发行草稿

发布者可用 [Release 附件工作流](../.github/workflows/release-assets.yml)。先在 GitHub 创建空白草稿，标签使用 pubspec 中的版本并加 v 前缀，目标为完整的 main 提交 SHA。选择 main 运行工作流，填入草稿的数字 ID，以及该提交成功的手动签名和生产 Pages 工作流运行 ID。打包任务核对来源、版本及校验和，生成通用与 ARM64 APK、静态包、源码包、离线指南及 SHA256SUMS。只有最后的上传任务取得仓库内容写权限。它核对草稿仍为空且目标匹配，上传后复核六个附件的 SHA-256，不能自动发布。请核对结果后再公开 Release，并检查其触发的生产部署。
