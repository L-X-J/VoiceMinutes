# 声笺界面预览

以下截图由 Flutter 直接渲染应用页面，使用虚构会议、姓名、时间与模拟音量。截图仅用于展示界面，不代表真实录音、发言人区分结果或云端联调结果。未使用用户数据和真实 API Key。

| 首页 | 录音 | 会议纪要 |
| --- | --- | --- |
| ![首页](home.png) | ![录音](recorder.png) | ![会议纪要](minutes.png) |
| 逐字稿 | 发言人 | 设置 |
| ![逐字稿](transcript.png) | ![发言人](speakers.png) | ![设置](settings.png) |
| 导入进度 | 模型与费用 | 百炼接入引导 |
| ![导入录音](import.png) | ![模型与费用](models.png) | ![百炼接入引导](key.png) |

导入页的时长、用时和进度为演示数据。模型页展示 1.0.1 内置清单与参考估价，实际可用模型和费用以百炼账户为准。

## 重新生成

在项目根目录运行以下命令。测试会更新本目录下的 PNG 图片。

```sh
flutter pub get
flutter test --no-pub tool/preview_test.dart
```

设置和模型页使用 390 × 920 逻辑像素，其余页面为 390 × 844。所有预览均按 2 倍像素比导出，不含手机系统栏。渲染时使用项目内的 Noto Sans SC 和 Flutter 的 Material Icons。不同设备的系统字体与留白可能略有差异。

## Android 1.0.0 安装实测

以下截图来自正式签名通用 APK 在 Android 10 x86_64 模拟器上的实际显示。分享测试使用应用随附的合成短句。

| 空白首页 | 确认导入分享 | 本机回听页 |
|---|---|---|
| ![首页实测](android-home.png) | ![分享确认实测](android-share.png) | ![导入完成](android-import.png) |

| 启动图标 | 覆盖升级后 | 录音控制页 |
|---|---|---|
| ![启动页](android-launch.png) | ![恢复旧数据](android-upgrade.png) | ![录音页](android-record.png) |

模拟器禁用主机音频，计时与音量指示仅可用于验证界面。覆盖升级与录音界面取自修正目录别名问题后的测试构建。

## 1.0.0 通用安装包

| 同签名升级 | 从桌面返回录音 | 保存后 |
|---|---|---|
| ![最终首页](Android-final-home.png) | ![继续计时](Android-background.png) | ![本机录音](Android-saved.png) |
