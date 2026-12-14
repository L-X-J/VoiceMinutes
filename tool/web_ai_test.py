"""Exercise the real browser transport, encoder worker and ADK with mocked HTTP.

Run from the repository root with Dart, Playwright and Chromium installed.
The Playwright route intercepts *all* requests, including the artificial localhost
origin. There is no listener, real key, paid API call or user recording.
"""
import argparse
import json
import os
import shutil
import subprocess
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic

from playwright.sync_api import sync_playwright

origin = "http://localhost:8761"
base = "https://dashscope.aliyuncs.com"
upload = "https://dashscope-file.oss-cn-beijing.aliyuncs.com/"
result = "https://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/result?Signature=example"


def mock(route, probe, counts, long):
    req = route.request
    url = req.url
    if probe.suffix == ".wasm":
        if url == origin + "/probe.js":
            return route.fulfill(content_type="text/javascript", body="""
              import('/probe.mjs').then(async runtime => {
                const app = await runtime.compileStreaming(fetch('/probe.wasm'))
                const instance = await app.instantiate({})
                instance.invokeMain()
              })
            """)
        if url == origin + "/probe.mjs":
            return route.fulfill(content_type="text/javascript", path=probe.with_suffix(".mjs"))
        if url == origin + "/probe.wasm":
            return route.fulfill(content_type="application/wasm", path=probe)
    if url == origin + ("/?long" if long else "/"):
        return route.fulfill(
            content_type="text/html",
            body='<title>vm-mock</title><script defer src="/probe.js"></script>',
            headers={"Referrer-Policy": "no-referrer"},
        )
    if url in (origin + "/vm_encode.js", origin + "/vm_lame.js", origin + "/probe.js"):
        path = probe if url.endswith("/probe.js") else "web" + url[len(origin):]
        return route.fulfill(content_type="text/javascript", path=path)
    if url == origin + "/api/relay":
        assert req.method == "POST" and req.headers.get("origin") == origin
        target = req.headers["x-vm-target"]
        if target.startswith(base + "/api/v1/uploads?"):
            assert req.headers["authorization"] == "Bearer mock"
            counts["policy"] += 1
            return route.fulfill(json={"data": {
                "upload_host": upload, "upload_dir": "test", "signature": "example",
                "policy": "example", "oss_access_key_id": "example",
                "x_oss_object_acl": "private", "x_oss_forbid_overwrite": "true",
            }})
        assert "authorization" not in req.headers
        if target == upload:
            data = req.post_data_buffer
            expected = (7200 if long else 300) * 6000
            assert expected < len(data) < expected + 10000
            print("Multipart bytes", len(data), flush=True)
            assert b".mp3" in data and b"audio/mpeg" in data
            counts["upload"] += 1
            return route.fulfill(status=200)
        if target == result:
            counts["result"] += 1
            return route.fulfill(json={"transcripts": [{"sentences": [{
                "text": "sample", "begin_time": 0, "end_time": 3000, "speaker_id": 1,
            }]}]})
    cors = {"Access-Control-Allow-Origin": origin}
    if url == base + "/api/v1/services/audio/asr/transcription":
        counts["submit"] += 1
        assert req.post_data_json["input"]["file_urls"][0].endswith(".mp3")
        return route.fulfill(headers=cors, json={"output": {"task_id": "example"}})
    if url == base + "/api/v1/tasks/example":
        counts["poll"] += 1
        return route.fulfill(headers=cors, json={
            "output": {
                "task_status": "SUCCEEDED", "task_id": "example",
                "results": [{"subtask_status": "SUCCEEDED", "transcription_url": result}],
            },
            "usage": {"duration": 7200 if long else 300, "input_tokens": 3900,
                      "output_tokens": 1550, "input_tokens_details": {"audio_tokens": 3900}},
        })
    if url == "https://text.example.invalid/v1/chat/completions":
        counts["custom"] += 1
        assert req.headers["authorization"] == "Bearer mock"
        text = json.dumps({"decisions": [
            {"text": "同意周五发布。", "evidenceSegmentIds": ["t0"]},
        ], "proposals": []})
        chunk = json.dumps({"choices": [{"delta": {"content": text}, "finish_reason": "stop"}]})
        return route.fulfill(headers=cors, content_type="text/event-stream",
                             body="data: " + chunk + "\n\ndata: [DONE]\n\n")
    route.abort()
    raise AssertionError("Unexpected request")


def run(probe, long):
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=os.getenv("BROWSER") or shutil.which("chromium"))
        context = browser.new_context(service_workers="block")
        counts = Counter()
        context.route("**/*", lambda route: mock(route, Path(probe), counts, long))
        page = context.new_page()
        page.on("pageerror", lambda error: print(error))
        if long:
            from web_audio_test import Memory
            with Memory(browser) as memory:
                start = monotonic()
                page.goto(origin + "/?long")
                page.wait_for_function("document.title === 'passed'", timeout=360000)
                elapsed = monotonic() - start
            print(f"120 minutes, elapsed {elapsed:.3f} s, baseline {memory.baseline} MiB, peak {memory.peak} MiB")
        else:
            page.goto(origin)
            page.wait_for_function("document.title === 'passed'", timeout=90000)
        assert counts == {"policy": 1, "upload": 1, "submit": 1, "poll": 2, "result": 2, "custom": 2}
        print(browser.version, counts)
        browser.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--wasm", action="store_true")
    parser.add_argument("--long", action="store_true", help="test a two-hour synthetic upload on Linux")
    options = parser.parse_args()
    wasm = options.wasm
    with TemporaryDirectory() as tmp:
        probe = Path(tmp) / ("probe.wasm" if wasm else "probe.js")
        target = ["wasm"] if wasm else ["js", "--csp", "-O2"]
        subprocess.run(["dart", "compile", *target, "-o", str(probe),
                        "tool/web_ai_probe.dart"], check=True)
        run(probe, options.long)
