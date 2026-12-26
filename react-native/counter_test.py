"""Run from the generated hello-android directory on a fresh emulator."""
import os
from pathlib import Path
import re
import subprocess
import time
import xml.etree.ElementTree as ET


def adb(*args):
    return subprocess.check_output(['adb', '-s', os.environ['ANDROID_SERIAL'], *args])


def counter(expected):
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        adb('shell', 'uiautomator', 'dump', '/sdcard/counter.xml')
        tree = ET.fromstring(adb('exec-out', 'cat', '/sdcard/counter.xml'))
        labels = {n.get('text') or n.get('content-desc'): n for n in tree.iter('node')}
        if expected in labels and '+' in labels and '−' in labels:
            print('Counter:', expected, flush=True)
            return labels
    raise AssertionError((expected, list(labels)))


if __name__ == '__main__':
    apk = Path('android/app/build/outputs/apk/debug/app-debug.apk')
    adb('install', str(apk))
    adb('shell', 'am', 'start', '-W', '-n', 'dev.pronto.hello_android/.MainActivity')
    controls = counter('0')
    views = adb('shell', 'dumpsys', 'activity', 'top')
    assert b'ReactTextView' in views and b'WebView' not in views and b'Div2View' not in views
    for button, value in [('+', '1'), ('+', '2'), ('−', '1')]:
        x, y, right, bottom = map(int, re.findall(r'\d+', controls[button].get('bounds')))
        adb('shell', 'input', 'tap', str((x + right) // 2), str((y + bottom) // 2))
        controls = counter(value)
