# 平台适配与自定义音频、存储、文件模块

## 入口与约定

这些适配器随主工程发布。移动端沿用应用内的 Flutter 平台通道，Web 端由 Dart 条件导入选择实现。没有第二套包版本或需要单独部署的客户端。

| 边界 | 移动实现 | 浏览器实现 |
|---|---|---|
| 音频 | [vm/audio](../lib/platforms/bridge_native.dart)，Android MainActivity 与 iOS AudioBridge | [Dart JS 互操作](../lib/platforms/bridge_web.dart)、[vm_audio.js](../web/vm_audio.js)、[解码 Worker](../web/audio/decode.js)、[采集 Worklet](../web/audio/capture.js) |
| 会议 | [原生 Vault](../lib/platforms/vault_native.dart) | [浏览器 Vault](../lib/platforms/vault_web.dart)、[vm_db.js](../web/vm_db.js)、[旧库转换](../lib/platforms/legacy_web.dart) |
| 文件 | [原生分享](../lib/platforms/export_native.dart) 和原生 Backups / AudioBackup | [下载和分享](../lib/platforms/export_web.dart)、[vm_files.js](../web/vm_files.js) |
| 上传 | [AAC](../lib/ai/aac.dart)、[IOClient](../lib/ai/transport_native.dart) | [MP3](../lib/ai/mp3_web.dart)、[BrowserClient](../lib/ai/transport_web.dart)、[受限代理](../functions/api/relay.js) |

`bridge.dart`、`vault.dart` 等使用 `dart.library.js_interop` 选择实现。不要根据浏览器报告的 Android 或 iOS 字样启动原生通道。Web 桥接在启动 Flutter 前按数据库、音频、文件顺序加载。修改协议时同时检查 JS、Wasm 和 StandardMessageCodec 的值类型。

## 音频协议

- `start({dir, encrypted})` 请求权限并建立录音。轮询 `status` 取得 dir、state、ms、level 和 error。暂停与恢复调用 pause、resume。stop 等待缓冲区写完，最后一次状态保存后由 ack 确认。recover 返回已提交时长。书签与会议元数据一起保存。
- 手机端传入 `journal: true` 时，Android 前台通知和 iOS 实时活动跟随原生采集状态。轻触卡片通过 `vm/audio` 向 Flutter 发送无参数的 `openJournal`，仅在长录音会话仍存在时打开管理页，不触发麦克风操作。
- 长录音的 `status` 和 `journalDrain` 保留 `state: paused`。仅当 `autoResume: true` 时表示系统暂时中断、原生端等待自动恢复，缺省按手动暂停处理。等待期间的 `pause` 取消恢复，`stop` 结束会话。恢复后从新的 `epoch` 继续采集，`ms` 不累计等待时间。
- `pick` 与 `importShare` 接收暂存目录、加密开关和自动处理选择。Web 的拖放事件触发共享导入确认。成功返回 name 和 ms，取消返回空值。importStatus 提供阶段和毫秒进度，cancelImport 请求取消。Worker 等待持久化确认后才解码下一块，避免无限排队。
- `read({dir,start,end})` 使用整数毫秒、左闭右开区间，返回小端 PCM16 单声道 16 kHz，每毫秒 32 字节。分块长度由音频元数据决定，恢复备份与现场录音可能不同。Web 编解码以 5 秒窗口提交。禁止拼装整场 PCM 进行模型上传。
- `play({dir,ms,speed})` 建立播放窗口。position 返回整数毫秒、播放标志和错误。定位时替换旧播放队列，最多提前调度三个音频块。暂停和停止分别调用 pausePlayer、stopPlayer。Web 的音量范围是 0 至 1，倍速会改变音调。禁止把通道的错误栈、原件内容或认证信息写入日志。

## 数据与文件

[迁移与故障恢复](data-migration.md)说明同源约束、事务和 Web Locks。文件备份使用[共用 VMB1 格式](web-files.md)。恢复时先排除重复编号，再暂存音频、校验元数据、提交会议，失败回滚此次预留的分块。相同编号的既有会议不覆盖。

## 许可证与维护

- 新增 Dart 直接依赖 `web 1.1.2` 采用 BSD-3-Clause，原本为传递依赖。Flutter 打包第三方声明。Noto Sans SC 的 OFL 随 [fonts](../assets/fonts/) 分发。
- Mediabunny 1.66.7 作为独立、未修改的解码模块分发，遵循 [MPL 2.0](../web/audio/MPL-2.0.txt)，[来源及源码包](../web/audio/NOTICE.txt)随站提供。替换时核对原包来源和许可。
- 编码 Worker 以独立模块导入原版 @breezystack/lamejs 1.2.7，沿用 LGPL-3.0，[声明和许可](../web/licenses.txt)随站提供。允许用户依其许可替换此模块。以上依赖各自的许可优先适用于该组件，项目自身的使用限制不扩展到它们。
- 变更前运行 `flutter analyze`、`flutter test`、`npm test`，随后按[部署指南](web-deployment.md)运行浏览器和 Pages 测试。移动端还须执行 C++、JVM、iOS 模拟器原生回归。涉及权限或后台行为时使用实体设备验收。
