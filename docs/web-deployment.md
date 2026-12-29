# 声笺 Flutter Web 与 Cloudflare Pages

生产站是 <https://voiceminutes.icxl.net>。Direct Upload 项目名为 `voiceminutes`，生产分支为 `main`。仓库根目录的 `web/` 放启动页、平台桥接代码、合成示例及授权说明，`lib/main.dart` 是各端共同入口。Node 用于 Wrangler、发布检查与测试，客户端由 Flutter 构建。

## 本地验证

使用 Flutter 3.50.3 和 Node 24。从仓库根目录运行以下命令。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
npm ci --ignore-scripts
npm test
npm run build:pages
npm run check:pages
npm run preview:pages
```

- `build:pages` 运行 `flutter build web --release --csp --no-web-resources-cdn --no-web-content-hash`。JS 入口与本地 CanvasKit 的文件名固定，以便部署脚本比对内容。Flutter 从 `pubspec.yaml` 生成 `build/web/version.json` 的版本和构建号，构建脚本再写入提交及关键资源 SHA-256。分支构建的 `tag` 为空，GitHub Release 静态附件会补入标签。生产发布请在干净检出中构建，切换 JS/Wasm 时使用干净的输出目录。
- `check:pages` 编译 Functions，并在回环地址 8788 端口启动临时 Wrangler 进程，核验版本、首页与资源字节、深链回退，以及无凭据 POST 的拒绝响应。该检查不向模型提供方发请求。`preview:pages` 用于之后的交互检查，地址为 <http://127.0.0.1:8788>。普通静态服务器没有 `/api/relay`。
- Web 入口使用根路径。Pages 对没有根 `404.html` 的站点默认启用单页路由回退，禁止把 API 重写成首页。`web/_routes.json` 只让 `/api/*` 经过 Functions。静态文件允许浏览器缓存，但每次使用前须重新验证，避免固定文件名跨版混用。不要配置覆盖源站缓存策略的强缓存规则。切换版本前请保存会议并结束录音，再刷新页面。
- Cloudflare 的文件和请求上限随产品及账户套餐而异。构建脚本在发布前检查单个静态文件最大 25 MiB 和条目数。提交的静态内容不能包含私人录音、密钥、配置备份或调试日志。

PR、手动 `checks` 和正式构建都会在单独的 runner 验证 WebAssembly release 以及 JavaScript 回退文件。要在本机另行构建，可使用独立的输出目录，保留 Pages 静态包。

```sh
flutter build web --wasm --release --no-pub --csp --no-web-resources-cdn --no-web-content-hash --output=build/web-wasm
BROWSER="$(command -v google-chrome)" python tool/web_app_test.py --build build/web-wasm
BROWSER="$(command -v microsoft-edge)" python tool/web_app_test.py --build build/web-wasm
BROWSER="$(command -v google-chrome)" python tool/web_markdown_test.py --build build/web-wasm
BROWSER="$(command -v microsoft-edge)" python tool/web_markdown_test.py --build build/web-wasm
```

### 使用下载的源码包

带提交标记的构建和部署命令需要 Git 检出。若使用不含 .git 的 Flutter 源码 ZIP，可在解压后的工程根目录运行以下本地命令。可直接将已构建的静态 ZIP 解压到空的 build/web 后跳过 Flutter 构建。通过 Wrangler 启动才能访问同源 Functions。生产发布请从已核验提交检出，避免部署缺少提交身份的临时文件。

```sh
flutter pub get --enforce-lockfile
flutter build web --release --csp --no-web-resources-cdn --no-web-content-hash
npm ci --ignore-scripts
npm run preview:pages
```

## 浏览器回归

CI 另在 Chrome 中运行 IndexedDB 迁移、文件下载及备份恢复、音频桥接和模拟 HTTP 的 AI 测试。手工复现可用 Python 3.12 在虚拟环境中执行以下命令。测试使用合成音频和虚拟麦克风。如需运行至两小时的合成导入测试，给音频脚本追加 `--long`。

```sh
python -m pip install playwright==1.62.0 psutil==7.2.2
export BROWSER="$(command -v google-chrome)"
python tool/web_storage_test.py --build build/web
python tool/web_app_test.py --screenshots /tmp/voiceminutes-screens
python tool/web_markdown_test.py --screenshots /tmp/voiceminutes-markdown
python tool/web_onboarding_test.py
python tool/web_download_test.py
python tool/web_usage_test.py
python tool/web_files_test.py
python tool/web_audio_test.py
python tool/web_ai_test.py
```

Markdown 浏览器脚本只使用示例会议和拦截的流式响应。它会检查系统提示词、服务请求数量、旧纪要转入历史、源码修改、导出文件字节和刷新后的内容。用 `BROWSER="$(command -v microsoft-edge)"` 可在另一份临时用户配置中复测 Edge。

## 权限和首次配置

1. 在 [Actions Secrets](https://github.com/L-X-J/VoiceMinutes/settings/secrets/actions) 配置 `CLOUDFLARE_API_TOKEN`。日常令牌只需目标账户 Cloudflare Pages 编辑权限。用仓库变量或 Secret 指定 `CLOUDFLARE_ACCOUNT_ID`。若省略账户 ID，令牌须能读取唯一可见账户。
2. 首次创建才需要限定在 `icxl.net` 的 Zone 读取和 DNS 编辑权限。在 [Android + Cloudflare Pages](https://github.com/L-X-J/VoiceMinutes/actions/workflows/android-release.yml) 手动选择 `main`、`release` 并勾选 `setup`。这也会构建签名 Android 包。已有站点保持 `setup` 关闭。也可以在本机通过安全凭据工具注入环境变量，完成上述检查后运行 `npm run deploy:pages -- --setup`。
3. 脚本核对账户、站点归属、分支和同名记录，只会为 `voiceminutes.icxl.net` 添加自定义域名与代理 CNAME，目标为项目实际分配的 Pages 子域名。同名冲突时停止。首次 DNS 或证书尚未生效时，可等其激活后重试。首次完成后换回日常低权限令牌。

仓库所有者可以在 `main` 手动选择 `check_access`，只读核对账户及项目权限。同时勾选 `setup` 可检查首次配置所需的区域访问。预检不会打包、部署或修改 DNS，也不能证明写权限可用。如遇 HTTP 403 或 10000，核查令牌有效期、目标账户、Pages 权限和来源限制。

预检显示 `Initial setup required` 表示此前的读取和冲突检查通过，尚未执行首次配置。如果 `GET dns_records` 返回 403，失败的是查询同名记录，未尝试写入。请在 Token 的 Zone Resources 中包含根区域 `icxl.net`，核对 Zone → DNS → Edit 及 DNS 记录读取能力。DNS Settings 是另一项权限。新建或轮换令牌后同步更新仓库的 `CLOUDFLARE_API_TOKEN`。

## 发布和回退

- 推送到原仓库 `main` 时，工作流比较整次推送前后 `pubspec.yaml` 的版本名和构建号，任一变化就正式打包。手动 `release` 可以重跑当前版本。PR 和手动 `checks` 不会部署。发布 GitHub Release 不再触发第二次部署。
- Android 签名、原生测试、模拟器升级、Web 和 Wasm 检查通过后，独立的部署任务下载同一次运行的 `VoiceMinutes-web-<提交 SHA>`，使用该提交的 Functions，复核 `main` 当前版本后串行发布。版本已经变化时停止旧任务。自动部署不会启用 `setup`。iOS 独立运行，结果只在[附加发行草稿](android-distribution.md#将构建产物附加到发行草稿)时核对。
- 从根目录执行 `npm run deploy:pages` 会将 `build/web/` 连同 `functions/` 发布。单独上传静态 ZIP 缺少代理，不能作为完整线上环境。发布后会在默认 `pages.dev` 与自定义域名各核对一遍。校验通过后在独立 Chrome 配置文件中从生产站加载应用，以合成会议验证同源旧库升级、刷新、回听和编辑，模型响应由测试代码模拟。可以在上述 Python 环境中设置 BROWSER 并运行 `python tool/web_deployed_test.py` 复查。若校验失败，检查域名、缓存规则和 Actions 日志，可从 Pages 的 Deployments 回滚到上次已验证版本。回滚不应清理浏览器数据库。旧客户端无法看到新库中新建或修改的会议。
- `/api/relay` 只代理受限的百炼与 OSS 操作。它接触相应的请求和响应，禁止记录请求体、凭据或签名地址。自定义节点由浏览器直接请求，节点需提供 HTTPS、允许站点来源以及对应的 CORS 方法和请求头。仅配置可信服务，不要将模型 Key 放入 Pages 构建变量。
