"""Exercise the actual Flutter Web download panel and About links in a disposable profile.

By default both the site and Release response are local. --live uses the published
site and anonymous GitHub API. In both cases new-tab targets are intercepted before
navigation to check their exact URLs without downloading an APK or leaving the app.
"""
import argparse
from contextlib import contextmanager
from functools import partial
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
import re
import shutil
from threading import Thread

from playwright.sync_api import sync_playwright
from web_app_test import Handler


API = "https://api.github.com/repos/L-X-J/VoiceMinutes/releases/latest"
OWNER = "https://github.com/L-X-J"
REPO = f"{OWNER}/VoiceMinutes"
RELEASES = f"{REPO}/releases"
VERSION = re.search(r"^version: (\d+\.\d+\.\d+)\+", Path("pubspec.yaml").read_text(), re.M)[1]
TAG = f"v{VERSION}"
BASE = f"{RELEASES}/download/{TAG}"
ARM = f"VoiceMinutes-{VERSION}-arm64.apk"
UNIVERSAL = f"VoiceMinutes-{VERSION}.apk"


@contextmanager
def site(build, live):
    if live:
        yield "https://voiceminutes.icxl.net"
        return
    Handler.csp = next(line.split(": ", 1)[1] for line in (build / "_headers").read_text().splitlines()
                       if "Content-Security-Policy:" in line)
    handler = partial(Handler, directory=str(build))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()


def fixture():
    return {
        "tag_name": TAG, "html_url": f"{RELEASES}/tag/{TAG}", "draft": False, "prerelease": False,
        "body": "## 声笺\n\n模拟发布数据，仅用于核验客户端入口和安装包链接。",
        "assets": [{"name": name, "state": "uploaded", "browser_download_url": f"{BASE}/{name}", "size": size}
                   for name, size in [(ARM, 31457280), (UNIVERSAL, 78643200), ("SHA256SUMS", 288),
                                      (f"VoiceMinutes-{VERSION}-debug.apk", 80), ("app.aab", 1024)]],
    }


def exercise(page, origin, screenshots, live):
    page.set_default_timeout(25000)
    errors, requests = [], []
    offline = False
    page.on("pageerror", lambda error: errors.append(error.name))
    wait = page.wait_for_timeout

    def intercept(route):
        req = route.request
        if req.url.startswith(origin + "/"):
            return route.continue_()
        if req.url == API:
            assert req.method == "GET"
            assert not {"authorization", "cookie", "referer"}.intersection(req.headers)
            requests.append(req.url)
            if live:
                return route.continue_()
            return route.fulfill(headers={"Access-Control-Allow-Origin": origin},
                                 status=403 if offline else 200, json={} if offline else fixture())
        if req.is_navigation_request() and req.url.startswith(OWNER):
            return route.fulfill(content_type="text/plain", body="Intercepted destination")
        errors.append("unexpected external request")
        return route.abort()

    def role(label):
        return page.get_by_role("button", name=re.compile("^" + re.escape(label) + r"(?:\s|$)")).first

    def tap(label):
        button = role(label)
        button.wait_for()
        rect = button.bounding_box()
        assert rect, label
        page.mouse.click(rect["x"] + rect["width"] / 2, rect["y"] + rect["height"] / 2)
        wait(500)

    def verify_target(label, url):
        original = page.url
        with page.context.expect_page() as child:
            tap(label)
        tab = child.value
        try:
            tab.wait_for_url(url, timeout=8000)
            assert tab.url == url
            assert tab.evaluate("window.opener === null")
        finally:
            tab.close()
        assert page.url == original

    def launch():
        page.locator("#launch").wait_for(state="detached", timeout=100000)
        wait(700)
        page.locator("flt-semantics-placeholder").evaluate("el => el.click()")
        wait(600)

    def shot(name):
        if screenshots:
            page.mouse.move(0, 0)
            wait(700)
            page.screenshot(path=screenshots / f"{name}.png")

    page.context.route("**/*", intercept)
    page.goto(origin)
    launch()
    tap("跳过")
    tap("保留演示会议")
    role("编辑摘要").wait_for()
    assert not requests
    with page.expect_response(API) as result:
        tap("客户端下载")
    response = result.value
    assert response.ok, response.status
    release = response.json()
    assert release["tag_name"] == TAG and not release["draft"] and not release["prerelease"]
    assert {ARM, UNIVERSAL, "SHA256SUMS"} <= {a["name"] for a in release["assets"] if a["state"] == "uploaded"}
    role("下载 ARM64 推荐版").wait_for()
    role("下载通用版").wait_for()
    shot("download")
    verify_target("下载 ARM64 推荐版", f"{BASE}/{ARM}")
    verify_target("下载通用版", f"{BASE}/{UNIVERSAL}")
    verify_target("SHA256SUMS", f"{BASE}/SHA256SUMS")
    verify_target("更新说明", f"{RELEASES}/tag/{TAG}")
    verify_target("全部发布版本", RELEASES)
    tap("关闭下载窗口")
    role("编辑摘要").wait_for()
    tap("设置")
    tap("关于声笺")
    role("开发者 L-X-J").wait_for()
    shot("about")
    verify_target("开发者 L-X-J", OWNER)
    verify_target("GitHub 项目仓库", REPO)
    verify_target("最新正式版", f"{RELEASES}/latest")
    verify_target("问题反馈", f"{REPO}/issues")
    tap("关闭设置")
    tap("切换主题")
    tap("客户端下载")
    role("下载通用版").wait_for()
    shot("download-dark")
    page.keyboard.press("Escape")
    role("编辑摘要").wait_for()
    page.set_viewport_size({"width": 360, "height": 800})
    wait(1000)
    tap("客户端下载")
    role("下载 ARM64 推荐版").wait_for()
    shot("download-mobile")
    assert requests == [API]
    tap("关闭下载窗口")
    if not live:
        offline = True
        page.reload()
        launch()
        tap("客户端下载")
        role("查看最新正式版").wait_for()
        assert not role("下载通用版").count()
        shot("download-fallback")
        verify_target("查看最新正式版", f"{RELEASES}/latest")
        assert requests == [API, API]
    assert not errors, errors
    mode = "live site and API" if live else "mocked API, including rate-limit fallback"
    print(f"Passed {TAG} ({mode}): APKs, SHA256SUMS, About links, new tabs, cache, mobile and dark mode.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--build", type=Path, default=Path("build/web"))
    parser.add_argument("--screenshots", type=Path)
    parser.add_argument("--live", action="store_true")
    args = parser.parse_args()
    if args.screenshots:
        args.screenshots.mkdir(exist_ok=True, parents=True)
    with site(args.build, args.live) as url, sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=os.getenv("BROWSER") or shutil.which("chromium"))
        print(browser.version, flush=True)
        tab = browser.new_page(viewport={"width": 1440, "height": 900}, locale="zh-CN", service_workers="block")
        try:
            exercise(tab, url, args.screenshots, args.live)
        except Exception:
            if args.screenshots:
                tab.screenshot(path=args.screenshots / "download-failure.png")
            raise
        finally:
            browser.close()
