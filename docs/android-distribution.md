# Android 正式签名

原有 [Android CI](../.github/workflows/check.yml) 保持调试构建和原生测试。发行者可继续在受信任的本机运行 `tool/release.sh`，或从 [独立手动工作流](../.github/workflows/android-distribution.yml) 构建正式包。两者都要求原版密钥库，无法从 APK 或公开证书恢复私钥。

1. 若使用 Actions，在原仓库设置受保护的 `android-distribution` Environment，限定 main，并由发行负责人审核运行和所选提交。仅在该环境配置 `VM_KEYSTORE_BASE64` 与 `VM_KEYSTORE_PASSWORD`，分别是原 PKCS12 的 Base64 和密钥库密码。别名为 `voiceminutes`。Base64 不提供加密，不应存进普通变量或粘贴到日志。若组织禁止托管签名文件，保留现有本机签名方式。
2. 手动运行时选择 main。工作流会比对[已发布版本的证书 SHA-256](verification.md)，再用已有的发布脚本生成通用 APK、ARM64 APK、AAB 和 SHA256SUMS。密钥与密码存于 runner 临时目录，构建结束删除。工作流验证产物校验和以及两份 APK 的签名证书，只上传这些发行文件。
3. 从对应提交下载构建产物，执行 `sha256sum -c SHA256SUMS`，并在已有安装的设备上验证覆盖升级、录音、旧数据和备份恢复。发行负责人确认后，将该提交的产物附到相同提交的 Release。手动签名工作流没有写入 Release 的权限。
