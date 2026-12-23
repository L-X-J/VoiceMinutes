"""Exercise the release build in an isolated Chrome/Edge profile. No external calls."""
import argparse
import json
import os
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import shutil
from threading import Thread
from time import monotonic

from playwright.sync_api import sync_playwright


class Handler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def end_headers(self):
        self.send_header("Content-Security-Policy", self.csp)
        self.send_header("Referrer-Policy", "no-referrer")
        super().end_headers()


def exercise(page, origin, screenshots):
    errors = []
    page.on("pageerror", lambda e: errors.append(e.name))
    page.set_default_timeout(45000)
    wait = page.wait_for_timeout
    chunk = json.dumps({"choices": [{"delta": {"content": "模拟会议结论"}, "finish_reason": "stop"}]})
    usage = json.dumps({"choices": [], "usage": {
        "prompt_tokens": 1322, "completion_tokens": 124, "total_tokens": 1446,
        "completion_tokens_details": {"reasoning_tokens": 18},
    }})
    asr = "qwen-audio-3.1-asr-flash"

    def intercept(route):
        url = route.request.url
        if url == origin + "/api/relay":
            assert "/models?" in route.request.headers["x-vm-target"]
            return route.fulfill(json={"data": [{"id": m} for m in (asr, asr + "-filetrans", "qwen-plus")]})
        if url == "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions":
            assert "response_format" not in route.request.post_data_json
            return route.fulfill(headers={"Access-Control-Allow-Origin": origin},
                                 content_type="text/event-stream",
                                 body=f"data: {chunk}\n\ndata: {usage}\n\ndata: [DONE]\n\n")
        if url.startswith(origin + "/"):
            return route.continue_()
        errors.append("unexpected external request")
        return route.abort()

    page.context.route("**/*", intercept)

    def until(check, label, timeout=60):
        # A JavaScript Promise is truthy before audio decoding or an IndexedDB
        # transaction completes. Poll only its resolved value in this profile.
        deadline = monotonic() + timeout
        while not check():
            if monotonic() >= deadline:
                raise AssertionError(label)
            wait(180)

    def show():
        page.locator("#launch").wait_for(state="detached", timeout=100000)
        wait(700)
        page.locator("flt-semantics-placeholder").evaluate("x=>x.click()")
        wait(600)

    def role(label, kind="button"):
        return page.get_by_role(kind, name=re.compile("^" + re.escape(label) + r"(?: |$)")).first

    def tap(label, kind="button"):
        print(label, flush=True)
        element = role(label, kind)
        element.wait_for()
        box = element.bounding_box()
        assert box, label
        page.mouse.click(box["x"] + box["width"]/2, box["y"] + box["height"]/2)
        wait(650)

    def enter(label, text):
        tap(label, "textbox")
        page.keyboard.press("ControlOrMeta+a")
        page.keyboard.insert_text(text)
        wait(350)

    def shot(name):
        if screenshots:
            screenshots.mkdir(exist_ok=True, parents=True)
            page.mouse.move(1, 1)
            wait(900)
            page.screenshot(path=screenshots / (name + ".png"))

    def rows():
        return {k: json.loads(v) for k, v in json.loads(page.evaluate("vmDB.readAll()")).items()}

    page.goto(origin)
    show()
    role("跳过").wait_for()
    shot("onboarding")
    tap("跳过")
    tap("保留演示会议")
    role("编辑源码").wait_for()
    initial = rows()
    assert initial["_settings"]["onboarded"]
    samples = Path(__file__).resolve().parents[1] / "web/demo/samples.json"
    expected = {row["id"] for row in json.loads(samples.read_text())}
    assert {key for key in initial if not key.startswith("_")} == expected
    shot("desktop")
    tap("切换主题")
    until(lambda: rows()["_settings"]["theme"] == "dark", "dark theme was not saved")
    shot("dark")
    tap("切换主题")
    tap("用户访谈复盘")
    page.wait_for_url("**/#/meeting/demo1")
    tap("产品迭代周会")
    page.wait_for_url("**/#/meeting/demo0")
    page.go_back()
    page.wait_for_url("**/#/meeting/demo1")
    page.go_forward()
    page.wait_for_url("**/#/meeting/demo0")
    wait(800)
    for name, width, height in [("tablet", 920, 980), ("mobile", 390, 844), ("desktop", 1440, 960)]:
        page.set_viewport_size({"width": width, "height": height})
        wait(950)
        role("播放").wait_for()
        if name != "desktop":
            assert not role("调整逐字稿和纪要宽度", "slider").count()
            shot(name)
    print("Workspace, theme, history and resizing passed", flush=True)
    # The timestamp shares a row with selectable text and a speaker button.
    role("00:31", "group").click(position={"x": 28, "y": 22}, force=True)

    def playing_transcript():
        position = page.evaluate("vmAudio.call('position')")
        return position["playing"] and position["ms"] >= 31910

    until(playing_transcript, "transcript did not start playback at the requested time")
    before_export = page.evaluate("vmAudio.call('position')")["ms"]
    tap("导出与分享")
    role("关闭导出与分享").wait_for()
    until(lambda: page.evaluate("vmAudio.call('position')")["ms"] > before_export + 1000,
          "playback did not continue under export", timeout=10)
    page.keyboard.press("Escape")
    page.wait_for_url("**/#/meeting/demo0")
    role("暂停").wait_for()
    wait(400)
    assert playing_transcript()
    tap("暂停")
    until(lambda: not page.evaluate("vmAudio.call('position')")["playing"], "playback did not pause")
    tap("林知远")
    enter("姓名", "讲者甲")
    tap("保存")
    until(lambda: rows()["demo0"]["names"]["S1"] == "讲者甲", "speaker name was not saved")
    tap("编辑源码")
    editor = page.get_by_role("textbox").filter(visible=True).last
    editor.focus()
    page.keyboard.press("ControlOrMeta+a")
    page.keyboard.insert_text("本地验证摘要")
    wait(350)
    tap("保存")
    until(lambda: rows()["demo0"]["markdown"] == "本地验证摘要", "manual summary was not saved")
    tap("导出与分享")
    page.wait_for_url("**/#/meeting/demo0?view=export")
    role("关闭导出与分享").wait_for()
    page.go_back()
    page.wait_for_url("**/#/meeting/demo0")
    role("编辑源码").wait_for()
    page.go_forward()
    page.wait_for_url("**/#/meeting/demo0?view=export")
    role("关闭导出与分享").wait_for()
    wait(500)
    assert role("MD", "checkbox").is_checked()
    shot("export")
    page.set_viewport_size({"width": 390, "height": 844})
    wait(800)
    tap("预览文件")
    role("下载文件").wait_for()
    shot("mobile-export")
    tap("调整导出内容")
    page.set_viewport_size({"width": 1440, "height": 960})
    wait(800)
    with page.expect_download() as download:
        tap("下载文件")
    assert "本地验证摘要" in download.value.path().read_text()
    tap("关闭导出与分享")
    page.wait_for_url("**/#/meeting/demo0")
    print("Transcript playback, speaker edits, manual edits and download passed", flush=True)
    tap("设置")
    page.wait_for_url("**/#/meeting/demo0?view=settings")
    role("关闭设置").wait_for()
    shot("settings")
    page.go_back()
    page.wait_for_url("**/#/meeting/demo0")
    role("编辑源码").wait_for()
    page.go_forward()
    page.wait_for_url("**/#/meeting/demo0?view=settings")
    role("关闭设置").wait_for()
    wait(500)
    tap("纪要设置")
    shot("minute-settings")
    tap("阿里云百炼")
    enter("API Key", "mock-offline-only")
    for width, height in [(1920, 1080), (1440, 900), (1280, 720), (1024, 768),
                          (768, 1024), (390, 844), (360, 800), (1440, 960)]:
        page.set_viewport_size({"width": width, "height": height})
        wait(700)
        role("关闭设置").wait_for(state="visible" if width >= 900 else "hidden")
        primary = role("仅本页使用").bounding_box()
        probe = role("测试连接").bounding_box()
        assert primary and probe, (width, primary, probe)
        gap_x = probe["x"] - primary["x"] - primary["width"]
        gap_y = probe["y"] - primary["y"] - primary["height"]
        assert gap_x >= 11 or gap_y >= 10, (width, gap_x, gap_y)
        shot(f"key-{width}x{height}")
    page.go_back()
    wait(500)
    tap("取消")
    page.wait_for_url("**/#/meeting/demo0?view=settings")
    tap("仅本页使用")
    print("Settings back/forward, responsive window, unsaved key and button spacing passed", flush=True)
    tap("模型与费用")
    tap("语音转写（ASR）")
    tap(asr)
    tap("保存模型选择")
    until(lambda: rows()["_settings"]["asrModel"] == asr, "model selection was not saved")
    tap("关闭设置")
    tap("对话修订")
    page.wait_for_url("**/#/meeting/demo0?view=revision")
    role("发送").wait_for()
    page.go_back()
    page.wait_for_url("**/#/meeting/demo0")
    role("编辑源码").wait_for()
    page.go_forward()
    page.wait_for_url("**/#/meeting/demo0?view=revision")
    role("发送").wait_for()
    wait(3600)  # Allow the model selection notification to clear the input.
    tap("精简到 500 字以内", "checkbox")
    tap("发送")
    tap("同意并发送")
    role("撤销上轮").wait_for()
    shot("revision")
    page.go_back()
    wait(500)
    tap("取消")
    page.wait_for_url("**/#/meeting/demo0?view=revision")
    assert rows()["demo0"]["markdown"] == "本地验证摘要"
    tap("应用修订")
    tap("确认应用")
    until(lambda: rows()["demo0"]["markdown"] == "模拟会议结论", "revision was not applied")
    page.reload()
    show()
    role("编辑源码").wait_for()
    assert not role("跳过").count() and not role("保留演示会议").count()
    [call] = rows()["demo0"]["usage"]
    assert call["stage"] == "revision" and call["totalTokens"] == 1446
    assert call["outputTokens"] == 124 and call["reasoningTokens"] == 18
    assert "模拟会议结论" not in str(call) and "本地验证摘要" not in str(call)
    assert rows()["demo0"]["markdownRevisions"][0]["markdown"] == "本地验证摘要"
    assert "mock-offline-only" not in str(rows()) + page.evaluate("JSON.stringify(localStorage)")
    tap("设置")
    tap("阿里云百炼")
    role("API Key", "textbox").wait_for()
    page.keyboard.press("Escape")
    role("立即录音").wait_for()
    wait(500)
    print("In-memory key, mock catalog, model switch, mock SSE revision and reload passed", flush=True)
    tap("立即录音")
    tap("已获同意，开始录音")
    until(lambda: page.evaluate("vmAudio.call('status')")["ms"] >= 1400, "recording did not start")
    tap("结束录音")
    tap("保存到会议库")
    until(lambda: len(rows().keys() - initial.keys()) == 1, "recording was not committed")
    wait(1200)
    with page.expect_file_chooser() as chooser:
        tap("导入录音")
    chooser.value.set_files("web/demo/demo1.mp3")
    until(lambda: len(rows().keys() - initial.keys()) == 2, "import was not committed")
    role("demo1", "heading").wait_for()
    assert initial.keys() <= rows().keys()
    assert any(r.get("title") == "demo1" and r["ms"] > 17000 for r in rows().values())
    assert not errors, errors
    print("Virtual microphone, short recording review and picker import passed", flush=True)


if __name__ == "__main__":
    args = argparse.ArgumentParser()
    args.add_argument("--build", type=Path, default=Path("build/web"))
    args.add_argument("--screenshots", type=Path)
    options = args.parse_args()
    Handler.csp = next(line.split(": ", 1)[1] for line in (options.build / "_headers").read_text().splitlines()
                       if "Content-Security-Policy:" in line)
    handler = partial(Handler, directory=str(options.build))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=os.getenv("BROWSER") or shutil.which("chromium"),
                                     args=["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"])
        print(browser.version, flush=True)
        tab = browser.new_page(viewport={"width": 1440, "height": 960}, locale="zh-CN", service_workers="block",
                               permissions=["microphone"])
        try:
            exercise(tab, f"http://127.0.0.1:{server.server_port}", options.screenshots)
        except Exception:
            if options.screenshots:
                options.screenshots.mkdir(exist_ok=True, parents=True)
                tab.screenshot(path=options.screenshots / "failure.png")
            raise
        finally:
            browser.close()
            server.shutdown()
