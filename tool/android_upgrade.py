"""Exercise signed APK upgrades on a clean, disposable API 35 emulator."""
from pathlib import Path
import os
import re
import subprocess
import time
import xml.etree.ElementTree as ET

APP = 'net.icxl.app.voiceminutes'


def adb(*args):
    return subprocess.check_output(['adb', *args], timeout=90)


def start(version, build):
    package = adb('shell', 'dumpsys', 'package', APP).decode()
    assert f'versionName={version}\n' in package, f'Expected version {version}'
    assert re.search(rf'\bversionCode={build}\b', package), f'Expected build {build}'
    adb('shell', 'am', 'start', '-W', APP + '/.MainActivity')
    time.sleep(6)


def find(label):
    for _ in range(15):
        focus = adb('shell', 'dumpsys', 'window')
        if re.search(rb'mCurrentFocus=.*Application Not Responding: com\.(android\.launcher|google\.android\.apps\.nexuslauncher)', focus):
            adb('shell', 'input', 'keyevent', 'BACK')
        time.sleep(2)
        if b'dumped to:' not in adb('shell', 'uiautomator', 'dump', '/sdcard/upgrade.xml'):
            continue
        for node in ET.fromstring(adb('exec-out', 'cat', '/sdcard/upgrade.xml')).iter('node'):
            if node.get('package') != APP:
                continue
            if label in (node.get('text'), node.get('content-desc')):
                x, y, right, bottom = map(int, re.findall(r'\d+', node.get('bounds')))
                return str((x+right)//2), str((y+bottom)//2)
    raise RuntimeError('Missing control: ' + label)


if __name__ == '__main__':
    version, build = next(line.split()[1].split('+') for line in
                          Path('pubspec.yaml').read_text().splitlines() if line.startswith('version:'))
    assert int(build) > 9
    assert adb('shell', 'getprop', 'ro.kernel.qemu').strip() == b'1'
    assert not adb('shell', 'pm', 'list', 'packages', APP).strip()
    adb('install', 'VoiceMinutes-1.1.0.apk')
    start('1.1.0', 9)
    adb('shell', 'input', 'tap', *find('跳过'))
    find('上传录音')
    adb('shell', 'am', 'force-stop', APP)
    adb('install', '-r', f'signed/VoiceMinutes-{version}.apk')
    start(version, build)
    # Opening the library without another onboarding confirms a persisted
    # setting survived and the production build could read the old vault.
    find('上传录音')
    Path(os.environ['RUNNER_TEMP'], 'upgrade.png').write_bytes(adb('exec-out', 'screencap', '-p'))
    print(f'Signed 1.1.0+9 → {version}+{build} upgrade retained completed onboarding and opened the library.')
