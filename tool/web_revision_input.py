"""Browser integration checks for focused revision input and visual zoom.

Run via web_usage_test.py --check-input with BROWSER set to Chrome or Edge.
Chromium drives an actual composition session in the isolated Flutter page.
This exercises browser IME events, not an installed OS candidate picker.
"""


def exercise_input(page, locate, shot):
    cdp = page.context.new_cdp_session(page)
    wait = page.wait_for_timeout

    def until(predicate):
        for _ in range(50):
            if page.evaluate(predicate):
                return
            wait(100)
        raise AssertionError(predicate)

    # The Flutter Web editor is a real textarea in the browser. Record only
    # event kinds from this synthetic test, never contents from a user profile.
    page.evaluate("""() => {
        window.imeProbe = {};
        window.addEventListener('compositionstart', e => {
            imeProbe.started = e.isTrusted;
        }, {capture: true, once: true});
        window.addEventListener('keydown', e => {
            imeProbe.candidateEnter = e.isTrusted && e.isComposing && e.key === 'Enter';
        }, {capture: true, once: true});
        // CDP commits the candidate via Input.insertText. Chromium marks
        // this synthetic compositionend as untrusted.
        window.addEventListener('compositionend', () => {
            imeProbe.ended = true;
        }, {capture: true, once: true});
    }""")
    until("document.activeElement.matches('input,textarea')")
    cdp.send('Input.imeSetComposition', {'text': 'zhengli', 'selectionStart': 7, 'selectionEnd': 7})
    until('window.imeProbe.started')
    wait(450)
    assert page.evaluate("document.activeElement.value") == 'zhengli'
    shot('revision-composing')
    # A native keydown while a candidate is active must not send an editing
    # request. The test IME commits its Chinese candidate in the next step.
    key = {'code': 'Enter', 'key': 'Enter', 'windowsVirtualKeyCode': 13}
    cdp.send('Input.dispatchKeyEvent', dict(key, type='rawKeyDown'))
    cdp.send('Input.dispatchKeyEvent', dict(key, type='keyUp'))
    until('window.imeProbe.candidateEnter')
    wait(1000)
    assert not locate('同意并发送').count(), 'Composition Enter submitted a prompt'
    assert page.evaluate("document.activeElement.value") == 'zhengli'
    cdp.send('Input.insertText', {'text': '整理'})
    until('window.imeProbe.ended')
    assert page.evaluate("document.activeElement.value") == '整理'
    page.keyboard.press('Shift+Enter')
    page.keyboard.insert_text('补充负责人')
    wait(500)
    expected = '整理\n补充负责人'
    assert page.evaluate("document.activeElement.value") == expected
    assert not locate('同意并发送').count(), 'Shift+Enter submitted a prompt'

    # Exercise actual visual-viewport scaling. Separately check a desktop
    # layout at 125% effective DPI, with a correspondingly narrower viewport.
    base = page.evaluate('({width: innerWidth, height: innerHeight, scale: devicePixelRatio})')
    cdp.send('Emulation.setPageScaleFactor', {'pageScaleFactor': 1.25})
    until("Math.abs(visualViewport.scale - 1.25) < .01")
    assert page.evaluate('visualViewport.width') < base['width']
    wait(450)
    shot('revision-zoom')
    cdp.send('Emulation.setPageScaleFactor', {'pageScaleFactor': 1})
    until("Math.abs(visualViewport.scale - 1) < .01")
    cdp.send('Emulation.setDeviceMetricsOverride', {
        'width': round(base['width'] / 1.25),
        'height': round(base['height'] / 1.25),
        'deviceScaleFactor': base['scale'] * 1.25,
        'mobile': False,
    })
    wait(800)
    assert page.evaluate('innerWidth') == round(base['width'] / 1.25)
    assert page.evaluate('devicePixelRatio') == base['scale'] * 1.25
    assert page.evaluate("document.activeElement.value") == expected
    for label in ['关闭AI 对话修订', '发送', '应用修订']:
        bounds = locate(label).bounding_box()
        assert bounds and 0 <= bounds['x'] <= base['width']/1.25 - bounds['width']
        assert 0 <= bounds['y'] <= base['height']/1.25 - bounds['height']
    shot('revision-125-percent')
    # Once composition is over, the same key must take the regular send path.
    page.keyboard.press('Enter')
    locate('同意并发送').wait_for()
    cdp.detach()
    print('Browser IME simulation, candidate Enter, newline, visual zoom and 125% DPI passed.', flush=True)
