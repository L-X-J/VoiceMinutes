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
