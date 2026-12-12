# 声笺网页版

在电脑上打开网页，点右侧决议或待办的时间戳，播放器会回到那句原话。拖动中间的分隔条可以调整逐字稿和纪要的宽度，双击可复位。窄屏可切换阅读区，左上角按钮可展开会议库。第一次打开会显示五场虚构的合成语音示例。

| 操作 | 用法 |
| --- | --- |
| 录音 | 使用 HTTPS 或本机地址，允许麦克风权限。录音前取得参会人同意，录音时保持页面打开，休眠、锁屏、浏览器回收标签页均可能中断。 |
| 导入 | 将一份音频拖入页面，或点「导入录音」。格式取决于浏览器的解码能力。导入保留原件，不自动上传。 |
| 查找和回听 | Ctrl / ⌘ + K 搜索会议。空格暂停或继续，左右方向键跳转 10 秒。可筛选发言人，点击姓名修改本场标注。 |
| 云端处理 | 在「设置」填入北京百炼 API Key，可选业务空间 ID。回到会议，点「转写并生成纪要」并确认费用。转写使用整场 Filetrans，纪要可选 qwen-plus、qwen-flash。 |
| 导出 | 可保存原始录音、Markdown 会议记录、TXT 逐字稿和 SRT 字幕。清理浏览器数据之前先导出。 |

## 数据和费用

- 网页端使用当前站点的 IndexedDB，录音和文本没有额外加密。其他设备、浏览器、网址和手机 App 不共享会议。无痕窗口关闭、清理网站数据或存储配额不足可能导致记录丢失。
- 应用只把百炼密钥放在当前页面内存中。录音、回放、搜索、手动编辑和导出无需百炼密钥。请只在信任的网址输入自己的 Key。
- 确认云端处理后，网页版的同源 Cloudflare Pages Functions 会接触并转发密钥、待转写音频、任务编号和逐字稿。本机版由本地 Node 服务转发。服务代码不保存请求内容，不打印密钥、临时凭证或录音，不向 OSS 发送百炼密钥。Cloudflare 和阿里云各自按服务条款处理网络请求，使用前请确认组织允许相应数据流转。
- 整场转写上限 2 小时。浏览器将音频转为 16 kHz 单声道，不足 5 分钟用 WAV，满 5 分钟用约 48 kbps MP3，每小时约 21.6 MB。长录音需在浏览器解码，内存和存储空间不足时建议改用手机 App。MP3 编码使用独立的 [LAME](https://lame.sourceforge.net/) 模块 [@breezystack/lamejs](https://github.com/shijinyu/lamejs)，构建后见 `/licenses.txt`。
- 确认提交可能产生百炼费用。停止等待不会取消已提交的任务。任务编号保存成功后可继续查询，已有逐字稿时只重新生成纪要。网络中断且未收到编号时，先核对百炼任务和账单，再决定是否重新提交。重要结论请回听核实。

## 本机开发

使用 Node.js 24，在仓库根目录执行以下命令。普通测试使用合成数据和模拟响应，无需云服务凭据。

```sh
cd webapp
npm ci --ignore-scripts
npm test
npm run dev
```

打开 <http://127.0.0.1:4173>。本机服务只监听回环地址。构建生成的 `dist/VoiceMinutes.html` 可单独打开预览，不支持云端处理，浏览器对本地文件的存储能力可能有限。

在 Cloudflare 本地运行时检查同源函数和页面，使用以下命令。纯静态服务器无法提供转写接口。

```sh
npm run build:pages
npm run check:pages
npm run preview:pages
```

## Cloudflare Pages 与 GitHub Release

生产地址为 <https://voiceminutes.icxl.net>，首次部署和证书签发后可用。Pages 项目使用 Direct Upload，项目名为 `voiceminutes`，生产分支为 `main`。[发布工作流](../.github/workflows/cloudflare-pages.yml) 仅在原仓库运行生产部署。

1. **首次配置**。在 Cloudflare 创建限定账户的 API 令牌，授予 Cloudflare Pages 编辑，以及仅限 `icxl.net` 的 Zone 读取和 DNS 编辑权限。通过本机凭据管理工具设置环境变量 `CLOUDFLARE_API_TOKEN`，不要写入代码或前端环境变量。在干净的 main 检出中，先运行上述安装、测试和 Pages 构建，再执行 `npm run deploy:pages -- --setup`。也可在仓库设置同名 Actions Secret，手动运行 [Pages 工作流](https://github.com/L-X-J/VoiceMinutes/actions/workflows/cloudflare-pages.yml)，选择 main 并勾选首次配置。
2. **域名绑定**。脚本读取实际分配的 `*.pages.dev` 地址，将 `voiceminutes.icxl.net` 添加为自定义域名并创建代理 CNAME。已有其他用途的同名记录会导致部署停止。不会改动根域、其他子域或域名服务器。证书激活时间较长时可在 Cloudflare 检查自定义域状态，稍后重新运行。
3. **日常凭据**。在 [Actions Secrets](https://github.com/L-X-J/VoiceMinutes/settings/secrets/actions) 设置 `CLOUDFLARE_API_TOKEN`，日常只需目标账户的 Pages 编辑权限。首次配置用过高权限令牌时，请换成发布专用令牌。脚本可自动选择唯一可见账户，无法枚举或有多个账户时，请将 `CLOUDFLARE_ACCOUNT_ID` 设为仓库变量或 Secret。工作流不需要百炼密钥或 Android 签名。
4. **发布**。发布 Release（含预发布）时，用该事件的提交构建并推送生产站。保存草稿、单独推标签不会发布。Web 相关 main 推送和 PR 只做检查。若用其他工作流的默认 `GITHUB_TOKEN` 发布 Release，GitHub 可能抑制后续事件，请由发行者发布或明确触发部署工作流。旧标签如果不含 Web 工程，需用 main 手动部署。
5. **核对与恢复**。脚本在 Pages 默认域名和自定义域名上检查 HTTPS、`/version.json` 中的提交、首页及无密钥 API 拒绝响应。手动运行且不勾选首次配置会重新发布 main。需要回退时，可在 Cloudflare Pages 的 Deployments 中选择上一个已验证的生产部署。

Cloudflare 的上传和运行时限制依套餐而异。Pages 构建只将 `dist/` 的静态内容与编译后的 Functions 发布到 Cloudflare。不要在 `public/` 放置任何真实会议录音、密钥或配置备份。
