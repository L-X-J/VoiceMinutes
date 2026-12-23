"""Exercise signed APK upgrades on a clean, disposable API 35 emulator."""
from pathlib import Path
import os
import re
import subprocess
import time
import xml.etree.ElementTree as ET

APP = 'net.icxl.app.voiceminutes'
SAMPLE = 'vmcheck'


def adb(*args):
    return subprocess.check_output(['adb', *args], timeout=90)


def start(version, build):
    package = adb('shell', 'dumpsys', 'package', APP).decode()
    assert f'versionName={version}\n' in package, f'Expected version {version}'
    assert re.search(rf'\bversionCode={build}\b', package), f'Expected build {build}'
    adb('shell', 'am', 'start', '-W', APP + '/.MainActivity')
    time.sleep(6)


def center(node):
    x, y, right, bottom = map(int, re.findall(r'\d+', node.get('bounds')))
    return str((x+right)//2), str((y+bottom)//2)


def document_target(nodes):
    # DocumentsUI includes the filename in the preview button's description.
    # Prefer the actual title even if the preview node comes first in the tree.
    filename = SAMPLE + '.mp3'
    exact_label = None
    for node in nodes.iter('node'):
        if not node.get('package', '').endswith('.documentsui'):
            continue
        label = node.get('text', '')
        description = node.get('content-desc', '')
        ident = node.get('resource-id', '').split('/')[-1]
        if 'preview' in ident.lower() or 'preview' in description.lower() or '预览' in description:
            continue
        if label == filename and ident == 'title':
            return center(node)
        if label == filename:
            exact_label = center(node)
    return exact_label


def find(label, *, picker=False):
    for attempt in range(15):
        focus = adb('shell', 'dumpsys', 'window')
        if re.search(rb'mCurrentFocus=.*Application Not Responding: com\.(android\.launcher|google\.android\.apps\.nexuslauncher)', focus):
            adb('shell', 'input', 'keyevent', 'BACK')
        time.sleep(2)
        if b'dumped to:' not in adb('shell', 'uiautomator', 'dump', '/sdcard/upgrade.xml'):
            continue
        nodes = ET.fromstring(adb('exec-out', 'cat', '/sdcard/upgrade.xml'))
        if picker:
            target = document_target(nodes)
            if target:
                return target
        else:
            for node in nodes.iter('node'):
                if node.get('package') != APP:
                    continue
                values = (node.get('text', ''), node.get('content-desc', ''))
                # Flutter may merge the title with the date and duration.
                if label in values or (label == SAMPLE and any(SAMPLE in v for v in values)):
                    return center(node)
        if picker and attempt == 3:
            # Some system images open an empty "Recent" collection.
            for node in nodes.iter('node'):
                if (node.get('package', '').endswith('.documentsui') and
                        node.get('content-desc') in ('Show roots', 'Open navigation drawer', '显示根目录')):
                    adb('shell', 'input', 'tap', *center(node))
                    break
        if picker and attempt >= 4:
            for node in nodes.iter('node'):
                if node.get('package', '').endswith('.documentsui') and node.get('text') in ('Downloads', '下载'):
                    adb('shell', 'input', 'tap', *center(node))
                    break
    Path(os.environ['RUNNER_TEMP'], 'upgrade-failed.png').write_bytes(adb('exec-out', 'screencap', '-p'))
    raise RuntimeError('Missing control: ' + label)


def import_sample():
    # Use Android's document picker and the shipping build's encrypted
    # import path. No microphone recording or direct access to the vault.
    path = '/sdcard/Download/' + SAMPLE + '.mp3'
    adb('push', 'web/demo/demo1.mp3', path)
    adb('shell', 'am', 'broadcast', '-a', 'android.intent.action.MEDIA_SCANNER_SCAN_FILE',
        '-d', 'file://' + path)
    adb('shell', 'input', 'tap', *find('上传录音'))
    adb('shell', 'input', 'tap', *find(SAMPLE, picker=True))
    find(SAMPLE)
    Path(os.environ['RUNNER_TEMP'], 'upgrade-before.png').write_bytes(adb('exec-out', 'screencap', '-p'))
    print('Imported a synthetic audio meeting before the upgrade.', flush=True)


if __name__ == '__main__':
    version, build = next(line.split()[1].split('+') for line in
                          Path('pubspec.yaml').read_text().splitlines() if line.startswith('version:'))
    assert int(build) > 10
    assert adb('shell', 'getprop', 'ro.kernel.qemu').strip() == b'1'
    assert not adb('shell', 'pm', 'list', 'packages', APP).strip()
    adb('install', 'VoiceMinutes-1.1.1.apk')
    # On API 35, the first background import requests notification permission.
    # Grant it only on this disposable emulator, before opening the picker.
    adb('shell', 'pm', 'grant', APP, 'android.permission.POST_NOTIFICATIONS')
    start('1.1.1', 10)
    adb('shell', 'input', 'tap', *find('跳过'))
    import_sample()
    adb('shell', 'am', 'force-stop', APP)
    adb('install', '-r', f'signed/VoiceMinutes-{version}.apk')
    start(version, build)
    # Missing on-device models trigger one independent recommendation.
    adb('shell', 'input', 'tap', *find('暂不下载'))
    # Both the onboarding setting and the imported meeting must survive.
    find('上传录音')
    find(SAMPLE)
    adb('shell', 'am', 'force-stop', APP)
    start(version, build)
    find(SAMPLE)
    Path(os.environ['RUNNER_TEMP'], 'upgrade.png').write_bytes(adb('exec-out', 'screencap', '-p'))
    print(f'Signed 1.1.1+10 → {version}+{build} upgrade retained completed onboarding and the synthetic meeting.')
