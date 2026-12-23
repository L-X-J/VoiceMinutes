"""Real Flutter Web with a synthetic meeting and intercepted streaming chat.

All requests except GETs for local static assets are blocked or served by fixtures.
BROWSER selects a Chrome or Edge binary. No API key, audio upload or ASR.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
from functools import partial
from http.server import ThreadingHTTPServer
from threading import Thread
from time import monotonic

from playwright.sync_api import sync_playwright
from web_app_test import Handler

PROMPT = '按讨论重点整理一份项目简报。只保留有依据的安排。'
DOCUMENT = """# 产品迭代简报

本轮优先调整 **首页与搜索**。首页采用第二版设计，将常用入口放在首屏。

## 首页布局

> 保留顶部搜索框，最近访问放到搜索框下方。

| 事项 | 负责人 | 时间 |
| --- | --- | --- |
| 交付设计稿 | 陈雨桐 | 周三前 |
| 核对搜索体验 | 项目组 | 待确认 |

## 交付前检查

- [x] 完成两轮方案评审
- [ ] 复核首屏布局
- [ ] 记录评审反馈

---

*合成会议 · 模拟模型输出*

![外部图片](https://blocked.invalid/tracking.png)
[不可执行](javascript:alert(1))
<script>alert(1)</script>
"""


def exercise(page, origin, screenshots):
    requests, errors = [], []
    page.on('pageerror', lambda error: errors.append(error.name))
    page.on('dialog', lambda dialog: (errors.append('unexpected script'), dialog.dismiss()))
    page.set_default_timeout(30000)

    def intercept(route):
        req = route.request
        if req.url == 'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions':
            payload = req.post_data_json
            requests.append(payload)
            assert 'response_format' not in payload and payload['stream']
            assert payload['messages'][0] == {'role': 'system', 'content': PROMPT}
            assert '林知远' in payload['messages'][1]['content']
            pieces = [DOCUMENT[:17], DOCUMENT[17:121], DOCUMENT[121:]]
            chunks = [json.dumps({'choices': [{'delta': {'content': value},
                                                'finish_reason': 'stop' if i == 2 else None}]})
                      for i, value in enumerate(pieces)]
            chunks.append(json.dumps({'choices': [], 'usage': {
                'prompt_tokens': 2730, 'completion_tokens': 180, 'total_tokens': 2910,
            }}))
            return route.fulfill(headers={'Access-Control-Allow-Origin': origin},
                                 content_type='text/event-stream',
                                 body=''.join('data: ' + part + '\n\n' for part in chunks + ['[DONE]']))
        if req.url.startswith(origin + '/') and req.method == 'GET':
            return route.continue_()
        errors.append('unexpected resource or paid request')
        return route.abort()

    page.context.route('**/*', intercept)
    wait = page.wait_for_timeout

    def until(check, message):
        deadline = monotonic() + 45
        while not check():
            if monotonic() >= deadline:
                raise AssertionError(message)
            wait(200)

    def activate():
        page.locator('#launch').wait_for(state='detached', timeout=60000)
        wait(800)
        page.locator('flt-semantics-placeholder').evaluate('e=>e.click()')
        wait(850)

    def button(label):
        return page.get_by_role('button', name=re.compile('^' + re.escape(label) + r'(?: |$)')).first

    def click(target):
        target.wait_for()
        box = target.bounding_box()
        assert box
        page.mouse.click(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
        wait(650)

    def tap(label):
        print(label, flush=True)
        click(button(label))

    def enter(text):
        # The source editor owns the platform input on open. Hidden
        # Flutter autocomplete elements may outlive other editors.
        if not page.evaluate("document.activeElement.matches('input,textarea')"):
            click(page.get_by_role('textbox').filter(visible=True).last)
        page.keyboard.press('ControlOrMeta+a')
        page.keyboard.insert_text(text)
        wait(450)

    def shot(name):
        if screenshots:
            screenshots.mkdir(exist_ok=True, parents=True)
            page.mouse.move(1, 1)
            wait(500)
            page.screenshot(path=screenshots / (name + '.png'))

    def rows():
        return {k: json.loads(v) for k, v in json.loads(page.evaluate('vmDB.readAll()')).items()}

    page.goto(origin)
    activate()
    for _ in range(3):
        tap('下一步')
    tap('开始使用')
    tap('保留演示会议')
    button('编辑源码').wait_for()
    tap('产品迭代周会')
    page.wait_for_url('**/#/meeting/demo0')
    before = rows()['demo0']
    shot('desktop')
    tap('设置')
    tap('纪要设置')
    shot('settings')
    enter(PROMPT)
    tap('展开编辑')
    tap('保存修改')
    until(lambda: rows()['_settings']['markdownPrompt'] == PROMPT, 'Prompt not saved')
    tap('阿里云百炼')
    enter('offline-only-demo')
    tap('仅本页使用')
    tap('关闭设置')
    assert not button('结构化纪要').count() and not requests
    tap('Markdown 操作')
    click(page.get_by_role('menuitem', name='重新生成', exact=True))
    shot('confirm')
    tap('确认处理')
    button('编辑源码').wait_for()
    assert len(requests) == 1
    until(lambda: rows()['demo0'].get('markdown') == DOCUMENT, 'Incomplete generation')
    after = rows()['demo0']
    assert after['markdown'] == DOCUMENT and after['markdownRevisions'][0]['markdown'] == before['markdown']
    assert after['segments'] == before['segments'] and after['names'] == before['names']
    [call] = after['usage']
    assert call['stage'] == 'markdown' and call['inputTokens'] == 2730 and call['outputTokens'] == 180
    assert call['usageSource'] == 'api' and call['amountSource'] == 'reference' and call['amount'] > 0
    assert PROMPT not in str(call) and '产品迭代简报' not in str(call)
    assert rows()['_settings']['defaultMinuteMode'] == 'markdown'
    wait(2000)
    shot('markdown')
    tap('源码')
    shot('source')
    tap('预览')
    tap('展开阅读')
    shot('expanded')
    tap('关闭')
    tap('编辑源码')
    enter(DOCUMENT + '\n本地补充。')
    tap('预览草稿')
    tap('保存')
    until(lambda: rows()['demo0']['markdown'].endswith('本地补充。'), 'Edited document not saved')
    assert rows()['demo0']['markdownRevisions'][0]['markdown'] == DOCUMENT
    assert not button('结构化纪要').count()
    assert len(requests) == 1
    page.context.grant_permissions(['clipboard-read', 'clipboard-write'], origin=origin)
    tap('Markdown 操作')
    click(page.get_by_role('menuitem', name='复制 Markdown 原文'))
    assert page.evaluate('navigator.clipboard.readText()') == rows()['demo0']['markdown']
    tap('Markdown 操作')
    click(page.get_by_role('menuitem', name='复制纯文本'))
    plain = page.evaluate('navigator.clipboard.readText()')
    assert '首页与搜索' in plain and '**' not in plain
    tap('导出与分享')
    page.wait_for_url('**/#/meeting/demo0?view=export')
    button('仅导出 Markdown 正文').wait_for()
    shot('markdown-export')
    with page.expect_download() as download:
        tap('下载文件')
    assert download.value.path().read_bytes() == rows()['demo0']['markdown'].encode()
    page.keyboard.press('Escape')
    page.wait_for_url('**/#/meeting/demo0')
    button('编辑源码').wait_for()
    wait(500)
    tap('切换主题')
    shot('markdown-dark')
    for width, height in [(1920, 1080), (1440, 900), (1280, 720), (1024, 768),
                          (768, 1024), (390, 844), (360, 800)]:
        page.set_viewport_size({'width': width, 'height': height})
        wait(900)
        button('编辑源码').wait_for()
        shot(f'markdown-{width}x{height}')
    page.set_viewport_size({'width': 1440, 'height': 900})
    wait(800)
    page.reload()
    activate()
    button('编辑源码').wait_for()
    assert rows()['_settings']['markdownPrompt'] == PROMPT
    assert rows()['demo0']['markdown'].endswith('本地补充。')
    assert rows()['demo0']['usage'] == [call]
    assert not button('跳过').count() and not button('保留演示会议').count()
    storage = page.evaluate('JSON.stringify([localStorage,sessionStorage])')
    assert PROMPT not in storage and 'offline-only-demo' not in storage + str(rows())
    assert len(requests) == 1 and not errors, errors
    print('One mock text call, no ASR, Markdown history, safe preview, MD download and reload passed.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--build', type=Path, default=Path('build/web'))
    parser.add_argument('--screenshots', type=Path)
    args = parser.parse_args()
    Handler.csp = next(line.split(': ', 1)[1] for line in (args.build / '_headers').read_text().splitlines()
                       if 'Content-Security-Policy:' in line)
    handler = partial(Handler, directory=str(args.build))
    with ThreadingHTTPServer(('127.0.0.1', 0), handler) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=os.getenv('BROWSER') or shutil.which('chromium'))
        print(browser.version, flush=True)
        tab = browser.new_page(viewport={'width': 1440, 'height': 900}, locale='zh-CN', service_workers='block')
        try:
            exercise(tab, f'http://127.0.0.1:{server.server_port}', args.screenshots)
        except Exception:
            if args.screenshots:
                args.screenshots.mkdir(exist_ok=True, parents=True)
                tab.screenshot(path=args.screenshots / 'failure.png')
            raise
        finally:
            browser.close()
            server.shutdown()
