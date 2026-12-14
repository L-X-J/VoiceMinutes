"""Run the release UI against disposable encrypted browser databases.

Set BROWSER to Chrome or Edge. --previous points to the verified, unpacked
v1.1.1 Web release for a same-origin upgrade. CI synthesizes the old metadata
layout if that optional local artifact isn't present. No cloud models.
"""
import argparse
import json
import os
import re
import shutil
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from time import monotonic

from playwright.sync_api import sync_playwright
from web_app_test import Handler


class App(Handler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=self.root, **kwargs)

    @classmethod
    def serve(cls, folder):
        cls.root = str(folder)
        cls.csp = next(line.split(": ", 1)[1] for line in
                       (folder / "_headers").read_text().splitlines()
                       if "Content-Security-Policy:" in line)


def exercise(browser, origin, args, upgrade):
    errors = []
    page = browser.new_page(viewport={"width": 1440, "height": 900}, locale="zh-CN",
                            service_workers="block")
    page.on("pageerror", lambda err: errors.append(err.name))
    page.set_default_timeout(30000)

    def local(route):
        if route.request.url.startswith(origin + "/") and route.request.method == "GET":
            return route.continue_()
        errors.append("unexpected external request")
        return route.abort()

    page.context.route("**/*", local)
    wait = page.wait_for_timeout

    def until(predicate):
        # Resolve IndexedDB requests in the page before evaluating the result.
        deadline = monotonic() + 40
        while not predicate():
            assert monotonic() < deadline, "browser state did not settle"
            wait(200)

    def button(label):
        return page.get_by_role("button", name=re.compile("^" + re.escape(label) + r"(?: |$)")).first

    def tap(label):
        print(label, flush=True)
        target = button(label)
        target.wait_for()
        box = target.bounding_box()
        assert box, label
        page.mouse.click(box["x"] + box["width"]/2, box["y"] + box["height"]/2)
        wait(600)

    def launch(build):
        print("Opening", build, flush=True)
        App.serve(build)
        page.goto(origin + "/")
        page.locator("#launch").wait_for(state="detached", timeout=90000)
        wait(750)
        page.locator("flt-semantics-placeholder").evaluate("el=>el.click()")
        wait(800)

    def rows():
        return {key: json.loads(value) for key, value in
                json.loads(page.evaluate("vmDB.readAll()")).items()}

    def shot(name):
        if args.screenshots:
            args.screenshots.mkdir(parents=True, exist_ok=True)
            page.mouse.move(1, 1)
            wait(500)
            page.screenshot(path=args.screenshots / (name + ".png"))

    def import_audio():
        before = set(rows())
        with page.expect_file_chooser() as chooser:
            tap("导入录音")
        chooser.value.set_files(args.build / "demo/demo1.mp3")
        until(lambda: len(rows()) > len(before))
        new = rows().keys() - before
        assert len(new) == 1
        return next(iter(new))

    try:
        previous = args.previous if upgrade else None
        launch(previous or args.build)
        initial = rows()
        demos = {key for key in initial if not key.startswith("_")}
        assert len(demos) == 5
        if not previous:
            assert initial["_settings"]["onboarded"] is False
            assert set(initial["_settings"]["webDemoIds"]) == demos
            button("跳过").wait_for()
        if not upgrade:
            shot("onboarding")
            tap("下一步")
            tap("上一步")
            for _ in range(3):
                tap("下一步")
            tap("开始使用")
            tap("稍后处理")
            button("清除演示会议").wait_for(state="detached")
            until(lambda: rows()["_settings"]["onboarded"] is True)
            launch(args.build)
            assert not button("跳过").count()
            tap("清除演示会议")
            button("确认清除").wait_for()
            shot("demo-delete")
            tap("取消")
            assert demos <= rows().keys()
            tap("清除演示会议")
            tap("确认清除")
            until(lambda: set(rows()) == {"_settings"})
            assert rows()["_settings"]["webDemoIds"] == []
            assert all(not page.evaluate("id=>vmDB.exists(id)", key) for key in demos)
            launch(args.build)
            assert not button("跳过").count()
            assert set(rows()) == {"_settings"}
            imported = import_audio()
            launch(args.build)
            assert set(rows()) == {"_settings", imported}
            assert page.evaluate("id=>vmDB.exists(id)", imported)
            print("Completed tour, postponed, cancelled, cleared and reloaded. Imported into empty library.")
        else:
            if not previous:
                tap("跳过")
                tap("保留演示会议")
                until(lambda: rows()["_settings"]["webDemosAcknowledged"])
            imported = import_audio()
            # 1.1.1 has no demo provenance. Preserve a changed demo, a row with
            # the wrong source audio and an actual import with a matching title.
            page.evaluate("""async user => {
              const current = JSON.parse(await vmDB.readAll());
              const changes = {};
              const prefs = JSON.parse(current._settings);
              delete prefs.webDemoIds;
              delete prefs.webProtectedDemoIds;
              delete prefs.webDemosAcknowledged;
              prefs.markdownPrompt = '已配置的系统提示词';
              changes._settings = JSON.stringify(prefs);
              changes.demo1 = JSON.stringify({...JSON.parse(current.demo1),notes:'合成编辑'});
              changes[user] = JSON.stringify({...JSON.parse(current[user]),title:'产品迭代周会'});
              await vmDB.putOriginal('demo2',await vmDB.getOriginal('demo3'));
              await vmDB.replace(JSON.stringify({changes,deleted:[]}));
            }""", imported)
            launch(args.build)
            assert not button("跳过").count()
            assert set(rows()["_settings"]["webDemoIds"]) == demos - {"demo2"}
            assert rows()["_settings"]["webProtectedDemoIds"] == ["demo1"]
            tap("保留演示会议")
            until(lambda: rows()["_settings"]["webDemosAcknowledged"])
            button("保留演示会议").wait_for(state="detached")
            launch(args.build)
            assert not button("保留演示会议").count()
            # Select an untouched sample while keeping the imported meeting.
            page.goto(origin + "/#/meeting/demo0")
            wait(900)
            tap("播放")
            until(lambda: page.evaluate("vmAudio.call('position')")["playing"])
            tap("设置")
            tap("数据与备份")
            tap("清除演示会议")
            button("确认清除").wait_for()
            tap("确认清除")
            until(lambda: "demo0" not in rows())
            page.wait_for_url("**/#/?view=settings")
            tap("关闭设置")
            launch(args.build)
            saved = rows()
            assert set(saved) == {"_settings", imported, "demo1", "demo2"}
            assert saved["demo1"]["notes"] == "合成编辑"
            assert saved["_settings"]["markdownPrompt"] == "已配置的系统提示词"
            assert saved[imported]["title"] == "产品迭代周会"
            for key in demos | {imported}:
                assert page.evaluate("id=>vmDB.exists(id)", key) == (key in saved)
            assert not button("跳过").count()
            print(("v1.1.1 release" if previous else "1.1.1 metadata fixture") +
                  " upgrade retained import, modified and unverified records and settings.")
        assert not errors, errors
    except Exception:
        shot("failure-onboarding")
        raise
    finally:
        page.context.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--build", type=Path, default=Path("build/web"))
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--screenshots", type=Path)
    options = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), App) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever, daemon=True).start()
        app = pw.chromium.launch(executable_path=os.getenv("BROWSER") or shutil.which("chromium"))
        try:
            print(app.version, flush=True)
            for upgrading in [False, True]:
                exercise(app, f"http://127.0.0.1:{server.server_port}", options, upgrading)
        finally:
            app.close()
            server.shutdown()
