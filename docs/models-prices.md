# 北京百炼模型与每分钟费用估算

内置价格核对于 2026 年 12 月 12 日。仅适用于北京地域、按量付费、常规在线推理、非思考模式。示例按人民币计算。模型授权、活动、首用额度及每次请求的实际阶梯以百炼控制台为准。

## 获取列表

声笺使用用户提供的百炼 API Key 调用[查询模型列表](https://help.aliyun.com/zh/model-studio/list-models)，使用中文结果和推理场景筛选条件分页读取。默认在北京公共域名 `dashscope.aliyuncs.com` 请求 `GET /api/v1/models`，已设置业务空间时使用对应的 `{WorkspaceId}.cn-beijing.maas.aliyuncs.com`。首个请求返回 400、404 或 405 时才尝试同域名的兼容列表 `/compatible-mode/v1/models`。查询不发送录音和会议文本，不执行模型推理。

音频理解可归入文本生成或多模态能力，因此应用查询时保留所有能力类别，再按已接入的音频模型 ID 筛选。文本模型按[结构化输出](https://help.aliyun.com/zh/model-studio/qwen-structured-output)的 JSON Object 支持范围、文本生成能力和输入输出模态筛选。模型目录可见并不保证当前业务空间有调用权限。内置候选也需用自己的账号验证。密钥页面的短句测试会发起真实调用，可能计费。

## 发言人和时间戳

三款语音模型均可在同一次转写中标注发言人。新会议整段提交，录音长度需要符合所选模型的上限。默认使用 `qwen-audio-3.1-asr-flash-filetrans` 和 `qwen-plus`。费用由自己的北京地域百炼账户结算。

- **录音文件转写 Filetrans** 通过[百炼文件转写 HTTP API](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-filetrans-http-api)提交一项异步任务，开启 `diarization_enabled`。说话人分离只支持单声道，官方建议音频不超过两小时，声笺据此限制为 120 分钟。用同一把 Key 上传至百炼临时存储，不需要另行购买或配置 OSS。
- **音频理解**采用[分角色转写](https://help.aliyun.com/zh/model-studio/audio-understanding)，适合 10 分钟以内的录音。[音频理解接口](https://help.aliyun.com/zh/model-studio/qwen-audio-understanding-http-api)接收任务提示和完整音频，按提示输出发言人及时间范围。
- **语音识别 Flash** 采用[说话人分离](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-http-api)，适合 [5 分钟以内](https://help.aliyun.com/zh/model-studio/non-realtime-speech-recognition-user-guide)的录音。开启 `speaker_diarization_enabled` 后，模型返回包含发言人编号和毫秒时间戳的句子。

短录音模型通过同步请求直接接收完整音频。使用 Filetrans 时，应用保存任务编号，以便在中断后继续查询原任务。过期后如重新提交，可能再次收取整段转写费用。详见[任务和发言人说明](models.md)。

## 估算依据

优先采用本次列表返回的标准时段、可识别首档单价。缺少合适单价时按[百炼模型调用价格](https://help.aliyun.com/zh/model-studio/model-pricing)中的北京地域内置原价估算。无法核对的模型显示暂无价格，不按零价计入合计。在线单价保留在当前应用进程内，重启后可重新查询。离线候选列表不提供离线推理服务。

| 模型 | 输入单价（元/百万 Token） | 输出单价（元/百万 Token） | 参考费用（元/分钟） |
| --- | --- | --- | --- |
| qwen-audio-3.1-asr-flash-filetrans（默认转写） | 0.8 | 2.7 | 0.001461 |
| qwen-audio-3.1-understanding | 6 | 2.7 | 0.005697 |
| qwen-audio-3.1-asr-flash | 0.8 | 2.7 | 0.001461 |
| qwen-plus（默认纪要） | 0.8 | 2 | 0.0026 |
| qwen-flash | 0.15 | 1.5 | 0.00105 |

- 语音识别 Flash 和 Filetrans 均参考[同步语音识别 API 开启说话人分离的示例](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-http-api)，6 秒音频输入 78、输出 31 个 Token，等比换算为每分钟输入 780、输出 310 个 Token。Filetrans 的估价借用同系列模型的用量样例，实际消耗请核对任务账单。按内置单价计算，(780 × 0.8 + 310 × 2.7) ÷ 1,000,000 = 0.001461 元。
- 音频理解沿用相同的语音和分角色转写用量假设，每分钟另计约 30 个提示词输入 Token。按内置单价计算，(810 × 6 + 310 × 2.7) ÷ 1,000,000 = 0.005697 元。该用量仅用于比较模型，实际用量随语速、语言、提示词和发言人切换频率而变化。
- 文本处理以每分钟合计 2,000 输入和 500 输出 Token 为估算假设，覆盖校对、决议及待办提取、证据核查与汇总。短会议的固定提示词、长上下文、重试和重新生成均可能显著改变单价或用量。
- 默认组合 Filetrans 加 qwen-plus 合计约 **0.004061 元/分钟**，30 分钟约 0.12 元，60 分钟约 0.24 元，120 分钟约 0.49 元。音频理解加 qwen-plus 约 0.008297 元/分钟。示例未计入折扣、重新提交及其他重试，实际金额以百炼账单为准。

开发测试覆盖模拟分页、过滤、费用换算、错误脱敏与重定向拦截。未使用个人密钥验证授权列表或真实费用。无密钥时实测北京公共模型列表接口返回 401。
