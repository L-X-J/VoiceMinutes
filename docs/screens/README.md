# 声笺 1.1.2 · 浏览器实测截图

以下画面来自 Chrome 和 Edge 中运行的 Flutter Web 发布构建，使用合成会议和拦截的模型响应。图中费用用于演示计算方法。下载面板使用模拟发布数据，实际附件以 [GitHub 最新正式版](https://github.com/L-X-J/VoiceMinutes/releases/latest)为准。

[首次引导](1.1.2/onboarding.png) · [了解演示会议](1.1.2/demo-notice.png) · [清除前核对](1.1.2/demo-delete.png) · [会议工作区](1.1.2/desktop.png) · [设置](1.1.2/settings.png) · [开发者和仓库](1.1.2/about.png) · [客户端下载](1.1.2/download.png)

## 导出前核对内容

![选择格式、纪要和逐字稿后在右侧查阅文档](1.1.2/export.png)

[深色主题与仅导出 Markdown 正文](1.1.2/dark.png)

## 预览修订和核对费用

![左侧查阅原文证据，右侧对话修订](1.1.2/revision.png)

[自由 Markdown 阅读](1.1.2/markdown.png) · [修订预览](1.1.2/markdown-revision.png) · [多轮对话](1.1.2/long-chat.png) · [首次生成提示](1.1.2/prompt-hint.png)

![展开修订记录核对 Token 及当时适用的价格](1.1.2/usage.png)

## 窄屏浏览器

| 引导 | 会议 | 导出 | 修订 |
|---|---|---|---|
| ![新手引导](1.1.2/mobile-onboarding.png) | ![窄屏会议](1.1.2/mobile.png) | ![窄屏全屏导出](1.1.2/mobile-export.png) | ![修订输入](1.1.2/mobile-revision.png) |

[复现首次使用与升级](../../tool/web_onboarding_test.py) · [工作区](../../tool/web_app_test.py) · [用量及修订](../../tool/web_usage_test.py) · [下载与关于](../../tool/web_download_test.py)

# 声笺 1.1.1 · 真实浏览器界面

在本地 Flutter Web 发布构建上使用合成会议。Chrome 录制了设置、确认和文档流程。Edge 演示百炼配置在窗口缩放时的布局。截图中的凭据为离线测试值，文字模型响应由测试拦截器提供。窄屏截图均来自浏览器。复现脚本见 [Markdown 流程](../../tool/web_markdown_test.py) 和 [工作区](../../tool/web_app_test.py)。

![工作区和设置窗口](1.1.1/settings.png)

[结构化纪要](1.1.1/desktop.png) · [单场模式、模型和费用](1.1.1/confirm.png) · [百炼配置](1.1.1/key-desktop.png)

![自由 Markdown 文档](1.1.1/markdown.png)

| 手机宽度的文档 | 窄屏全页设置 |
|---|---|
| ![深色主题](1.1.1/markdown-mobile.png) | ![百炼配置按钮](1.1.1/key-mobile.png) |

# 声笺 1.1.0 · 浏览器截图

使用本地 Flutter JavaScript release 构建、Chrome 和应用内的合成会议示例。下方窄屏来自改变浏览器窗口尺寸。可用 [web_app_test.py](../../tool/web_app_test.py) 的 `--screenshots` 参数复现。

![桌面会议库、逐字稿、纪要和播放器](1.1/desktop.png)
![深色主题](1.1/dark.png)

| 平板宽度 | 手机宽度 |
|---|---|
| ![双栏](1.1/tablet.png) | ![单栏](1.1/mobile.png) |

## 移动端模拟器

以下为 GitHub Actions 模拟器实际启动的调试包。Android 在系统启动器退出前台后截图，iOS 重新打开加密资料库后截图。

| [Android API 35](https://github.com/L-X-J/VoiceMinutes/actions/runs/49196310959) | [iOS 模拟器](https://github.com/L-X-J/VoiceMinutes/actions/runs/49200584783) |
|---|---|
| <img src="1.1/android-emulator.png" alt="Android 录音引导" width="310"> | <img src="1.1/ios-simulator.png" alt="iOS 录音引导" width="310"> |

### Android 正式签名覆盖安装

[API 35 模拟器](https://github.com/L-X-J/VoiceMinutes/actions/runs/49209818884)先安装 1.0.6 通用版，完成引导，再使用 1.1.0 通用版覆盖安装。重新打开后直接显示空会议库，保留了引导设置。

<img src="1.1/android-upgrade.png" alt="覆盖升级后的 Android 会议库" width="310">

# 声笺 1.0.6 界面预览

以下截图由 Flutter 渲染，使用虚构的会议、姓名和时间。录音音量和对话修订回复均为模拟数据。生成截图时未使用真实密钥，也没有录音或调用云服务。点击图片可查看大图。

## 开始录音或导入

| 新手引导 | 首页 | 录音与标记 |
| --- | --- | --- |
| ![首次启动时介绍录音和标记](onboarding.png) | ![首页和最近会议](home.png) | ![正在录音和三个重点标记](recorder.png) |
| 短录音确认 | 分享导入 | 本机导入进度 |
| ![录音不足一分钟，可保存、存档或放弃](review.png) | ![本次导入不加密的提示](share.png) | ![本机解码和加密进度](import.png) |

- 可以在「设置 → 新手引导」重看介绍。短录音示例用 32 秒静音模拟未检测到明显人声的情况。
- 本机录音默认加密。分享导入图演示了关闭「本次导入加密」后的提示，只影响这份副本。导入图显示本机处理进度，实际耗时取决于音频和设备。

## 纪要生成中核对发言人

| 转写完成后点「核对发言人」 | 点姓名旁的铅笔即可改名 |
| --- | --- |
| ![在进度卡片中核对发言人](speaker-progress.png) | ![回听、改名和合并入口](speaker-review.png) |

## 核对、编辑和分享

| 会议纪要 | 逐字稿 | 本场发言人 |
| --- | --- | --- |
| ![纪要中的时间可用于回听](minutes.png) | ![逐字稿和发言时间](transcript.png) | ![按发言人回听和合并](speakers.png) |
| 编辑待办 | 对话修订 | 选择导出内容 |
| ![编辑负责人、截止时间和原文引用](edit.png) | ![模拟修改摘要后的草稿对照](revision.png) | ![选择导出摘要、决议和待办](export-options.png) |

对话修订图只展示草稿。下图中的 PDF 正文预览沿用原摘要，包含决议和待办，未勾选逐字稿。导出文件不加密，请核对姓名、文件名及分享对象。

## 导出预览与服务设置

| PDF 正文预览 | 设置 | 百炼接入 |
| --- | --- | --- |
| ![核对文件名与导出正文](export-preview.png) | ![设置页中的版本和模型名称](settings.png) | ![百炼密钥接入引导](key.png) |
| 模型与费用 | DeepSeek 官方 | 自定义兼容接口 |
| ![内置模型清单与每分钟估价](models.png) | ![选择 DeepSeek 模型和思考强度](text-service.png) | ![配置自定义接口地址、模型与输出格式](custom-service.png) |

「设置 → 模型与费用 → 纪要服务与思考强度」可以更换文字服务。录音仍交由百炼转写。图中模型页使用内置清单，价格仅供参考，实际费用以各服务商账单为准。

## 重新生成

在项目根目录运行以下命令。测试会更新本目录中的应用界面截图，保留下方的历史实测截图。

```sh
flutter pub get
flutter test --no-pub tool/preview_test.dart
```

预览宽度为 390 逻辑像素，默认高度为 844 逻辑像素。较长的表单和会议详情页按内容增高。所有图片按 2 倍像素比导出，不含手机系统栏。渲染时使用项目内的 Noto Sans SC 和 Flutter 的 Material Icons。不同设备的系统字体与留白可能略有差异。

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
