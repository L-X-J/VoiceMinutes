"""First generation, revision drafts, metering and navigation on the built Flutter app.

Use an isolated profile and a synthetic non-sample meeting. Only local GETs
and intercepted SSE are allowed. No credentials, uploads or real AI calls.
"""
import argparse
import json
import os
import re
from pathlib import Path
from functools import partial
from http.server import ThreadingHTTPServer
from threading import Thread
from playwright.sync_api import sync_playwright
from web_app_test import Handler
from web_markdown_test import DOCUMENT


def exercise(page, origin, shots, check_input=False):
    page.set_default_timeout(25000)
    calls, errors = [], []
    page.on('pageerror', lambda e: errors.append(e.name))
    wait = page.wait_for_timeout

    def reply(route):
        request = route.request
        if request.url.startswith(origin + '/') and request.method == 'GET':
            return route.continue_()
        if request.url != 'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions':
            errors.append('unexpected network request')
            return route.abort()
        payload = request.post_data_json
        assert payload['stream'] and 'response_format' not in payload
        calls.append(payload)
        document = DOCUMENT.split('---\n\n*合成')[0]
        if len(calls) > 1:
            document = document.replace('产品迭代简报', '首页与搜索 · 交付计划')
            document += '\n## 核对清单\n\n' + '\n'.join(f'- 第 {i} 项检查，记录反馈并核对原文。' for i in range(1, 81))
        data = [
            {'choices': [{'delta': {'content': document[:37]}}]},
            {'choices': [{'delta': {'content': document[37:]}, 'finish_reason': 'stop'}]},
            {'choices': [], 'usage': {'prompt_tokens': 2658 + len(calls) * 130,
                                       'completion_tokens': 456 + len(calls) * 70,
                                       'prompt_tokens_details': {'cached_tokens': 500}}},
        ]
        return route.fulfill(content_type='text/event-stream',
                             headers={'Access-Control-Allow-Origin': origin},
                             body=''.join('data: ' + json.dumps(chunk) + '\n\n' for chunk in data)
                                  + 'data: [DONE]\n\n')

    def rows():
        return {k: json.loads(v) for k, v in json.loads(page.evaluate('vmDB.readAll()')).items()}

    def activate():
        page.locator('#launch').wait_for(state='detached', timeout=60000)
        wait(700)
        page.locator('flt-semantics-placeholder').evaluate('x=>x.click()')
        wait(900)

    def locate(label, role='button'):
        return page.get_by_role(role, name=re.compile('^' + re.escape(label) + '(?: |$)')).first

    def click(element):
        element.wait_for()
        box = element.bounding_box()
        assert box
        page.mouse.click(box['x'] + box['width']/2, box['y'] + box['height']/2)
        wait(530)

    def tap(label, role='button'):
        print(label, flush=True)
        click(locate(label, role))

    def shot(name):
        # Flutter consumes Escape to dismiss a hovered Tooltip before a
        # dialog. Keep the same pointer and focus state with or without PNGs.
        page.mouse.move(2, 2)
        wait(500)
        if shots:
            page.screenshot(path=shots / (name + '.png'))

    page.context.route('**/*', reply)
    page.goto(origin)
    activate()
    tap('跳过')
    tap('保留演示会议')
    # Seed just the synthetic transcript via the same encrypted vault used by
    # legacy migration. Leave out usage, to represent a 1.1.1 non-demo row.
    meeting = rows()['demo0']
    meeting.update(id='synthetic1', title='首页与搜索体验评审', minutes={}, markdown='',
                   created='2026-12-14T09:30:00.000', status='transcribed',
                   progress=.71, minuteMode='structured', minuteModeConfirmed=True)
    page.evaluate("row => vmDB.replace(JSON.stringify({changes: {synthetic1: JSON.stringify(row)}, deleted: []}))", meeting)
    page.goto(origin + '/#/meeting/synthetic1')
    page.reload()
    activate()
    assert not rows()['_settings'].get('promptHintShown')
    tap('设置')
    tap('阿里云百炼')
    tap('API Key', 'textbox')
    page.keyboard.insert_text('synthetic-only')
    tap('仅本页使用')
    tap('关闭设置')
    tap('自由 Markdown')
    tap('生成自由 Markdown')
    tap('确认处理')
    locate('前往纪要设置').wait_for()
    wait(450)  # Let the completion bar finish entering before clicking.
    assert len(calls) == 1 and rows()['_settings']['promptHintShown']
    assert rows()['synthetic1']['usage'][0]['inputTokens'] == 2788
    shot('prompt-hint')
    tap('前往纪要设置')
    locate('恢复默认提示词').wait_for()
    assert 'section=minutes' in page.url
    tap('关闭设置')
    tap('对话修订')
    editor = page.get_by_role('textbox').filter(visible=True).last
    click(editor)
    if check_input:
        from web_revision_input import exercise_input
        exercise_input(page, locate, shot)
        assert len(calls) == 1 and not errors, errors
        return
    page.keyboard.insert_text('请突出交付时间，')
    page.keyboard.press('Shift+Enter')
    page.keyboard.insert_text('并在文末补充核对清单。')
    wait(350)
    for w, h in [(390, 844), (1024, 768), (1440, 900)]:
        page.set_viewport_size({'width': w, 'height': h})
        wait(650)
        if w == 390:
            shot('mobile-revision')
    click(editor)
    page.keyboard.press('Enter')
    wait(500)
    tap('同意并发送')
    locate('撤销上轮').wait_for()
    assert len(calls) == 2
    request = json.loads(calls[-1]['messages'][-1]['content'])['request']
    assert '交付时间' in request and '\n' in request and '核对清单' in request
    shot('markdown-revision')
    # Several more requests exercise independent scrolling and long threads.
    for i in range(5):
        click(editor)
        page.keyboard.insert_text(f'请再核对第 {i+1} 项安排是否有原文依据。')
        tap('发送')
        locate('发送').wait_for()
    assert len(calls) == 7
    locate('查看第 6 轮草稿').wait_for()
    shot('long-chat')
    page.keyboard.press('Escape')
    wait(600)
    tap('离开')
    assert '核对清单' not in rows()['synthetic1']['markdown']
    assert len(rows()['synthetic1']['usage']) == 7
    tap('用量与费用')
    click(page.get_by_text(re.compile('对话修订 · 6 次')).first)
    shot('usage')
    tap('关闭用量明细')
    tap('切换主题')
    tap('导出与分享')
    shot('dark')
    page.keyboard.press('Escape')
    wait(550)
    page.set_viewport_size({'width': 360, 'height': 800})
    wait(800)
    shot('mobile')
    page.reload()
    activate()
    assert rows()['_settings']['promptHintShown']
    assert not locate('前往纪要设置').count()
    history = rows()['synthetic1']['usage']
    assert len(set(c['id'] for c in history)) == len(history) == 7
    assert sum(c['stage'] == 'revision' for c in history) == 6
    assert all(c['amountSource'] == 'reference' for c in history)
    assert '核对清单' not in str(history) and 'synthetic-only' not in str(rows())
    assert not errors, errors
    print('First successful generation, deep link, draft, 6 revisions, persistent usage and dark mode passed.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--build', type=Path, default=Path('build/web'))
    parser.add_argument('--screenshots', type=Path)
    parser.add_argument('--check-input', action='store_true', help='Check browser composition and zoom before sending a revision')
    args = parser.parse_args()
    Handler.csp = next(line.split(': ', 1)[1] for line in (args.build / '_headers').read_text().splitlines()
                       if 'Content-Security-Policy:' in line)
    with ThreadingHTTPServer(('127.0.0.1', 0), partial(Handler, directory=str(args.build))) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=os.environ['BROWSER'])
        print(browser.version, flush=True)
        tab = browser.new_page(viewport={'width': 1440, 'height': 900}, locale='zh-CN', service_workers='block')
        if args.screenshots:
            args.screenshots.mkdir(parents=True, exist_ok=True)
        try:
            exercise(tab, f'http://127.0.0.1:{server.server_port}', args.screenshots, args.check_input)
        except Exception:
            if args.screenshots:
                tab.screenshot(path=args.screenshots / 'failure.png')
                (args.screenshots / 'failure.txt').write_text(tab.locator('body').aria_snapshot())
            raise
        finally:
            browser.close()
            server.shutdown()
