"""Touches the gallery (gallery.sh) as a person does and checks what the page heard and the pixels drawn."""
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
import zlib

SHOTS = Path(sys.argv[1])


def adb(*args):
    return subprocess.check_output(['adb', '-s', os.environ['ANDROID_SERIAL'], *args])


def shell(*args):
    return adb('shell', *map(str, args)).decode()


def until(what, ask, seconds=30):
    deadline = time.monotonic() + seconds
    while True:
        answer = ask()
        if answer:
            print('ok  ', what, flush=True)
            return answer
        if time.monotonic() > deadline:
            shot('failed')
            raise AssertionError(f'{what}: {[(n.get("text"), n.get("content-desc")) for n in nodes()]}')


def nodes():
    # A dump fails while the screen moves; the next one is asked for.
    if 'dumped' not in shell('uiautomator', 'dump', '/sdcard/gallery.xml', '2>&1'):
        return []
    return list(ET.fromstring(adb('exec-out', 'cat', '/sdcard/gallery.xml')).iter('node'))


def bounds(node):
    return list(map(int, re.findall(r'\d+', node.get('bounds'))))


def find(label):
    # What a screen reader calls a view comes before a text that merely says the same, as a field's caption does.
    found = nodes()
    found = [n for by in ('content-desc', 'text') for n in found if n.get(by) == label]
    return bounds(found[0]) if found else None


def window():
    """Where the window is the page's: under the status bar and the cutout, whichever reaches lower, and over the navigation bar."""
    frames = re.findall(r'type=(\w+) frame=\[\d+,(\d+)\]\[\d+,(\d+)\]', shell('dumpsys', 'window'))
    top = max(int(foot) for kind, head, foot in frames if kind == 'statusBars' or kind == 'displayCutout' and int(head) == 0)
    return top, next(int(head) for kind, head, _ in frames if kind == 'navigationBars')


def shown(label, down=True):
    """The label's box, scrolled onto the screen whole: one the window cuts starts at the clear part's own top."""
    top, _ = window()
    for _ in range(12):
        b = find(label)
        if b and b[3] - b[1] > 8 and b[3] < 2250 and b[1] > top:
            return b
        shell('input', 'swipe', 1060, 1500, 1060, 1000 if down else 2000, 500)
        time.sleep(0.5)
    shot('failed')
    raise AssertionError(f'{label} is not on the screen')


def tap(b, x=0.5):
    shell('input', 'tap', int(b[0] + (b[2] - b[0]) * x), (b[1] + b[3]) // 2)


def heard(text):
    until(f'the page heard {text!r}', lambda: any(n.get('text') == text for n in nodes()))


def shot(name):
    data = adb('exec-out', 'screencap', '-p')
    (SHOTS / f'gallery-{name}.png').write_bytes(data)
    return data


def pixels(data):
    """screencap's 8-bit RGBA PNG as a function from x, y to the colour there."""
    at, idat = 8, b''
    while at < len(data):
        size, kind = struct.unpack('>I4s', data[at:at + 8])
        body = data[at + 8:at + 8 + size]
        if kind == b'IHDR':
            width, height, depth, colour = struct.unpack('>IIBB', body[:10])
            assert (depth, colour) in [(8, 6), (8, 2)]
        if kind == b'IDAT':
            idat += body
        at += size + 12
    n = 4 if colour == 6 else 3
    raw, stride, rows, last = zlib.decompress(idat), width * n, [], bytearray(width * n)
    for y in range(height):
        kind, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride) if kind else ():
            a = line[i - n] if i >= n else 0
            b, c = last[i], last[i - n] if i >= n else 0
            p = a + b - c
            line[i] = (line[i] + [0, a, b, (a + b) // 2, min((abs(p - a), 0, a), (abs(p - b), 1, b), (abs(p - c), 2, c))[2]][kind]) & 255
        rows.append(line)
        last = line
    return lambda x, y: tuple(rows[y][x * n:x * n + 3])


def near(got, want, by=40):
    return all(abs(g - w) <= by for g, w in zip(got, want))


def painted(name, checks):
    """Each check names a drawn element, a point in it as fractions of its box, and the colour wanted there."""
    boxes = {label: shown(label) for label, *_ in checks}
    boxes = {label: find(label) for label in boxes}
    at = pixels(shot(name))
    for label, x, y, want in checks:
        b = boxes[label]
        got = at(int(b[0] + (b[2] - b[0] - 1) * x), int(b[1] + (b[3] - b[1] - 1) * y))
        assert near(got, want), f'{label} at {x}, {y}: {got}, not {want}'
        print('ok  ', f'{label} at {x}, {y} is {got}', flush=True)
    return at


def density():
    return int(re.findall(r'\d+', shell('wm', 'density'))[-1]) / 160


def shapes():
    """Two 3 by 1 pictures wider than the screen: narrowed to the page's width with their shape kept, the second beside a word."""
    narrowed, sharing, word = shown('Narrowed'), shown('Sharing'), find('Beside')
    left, _, right, _ = shown('Fade')
    for label, b in [('Narrowed', narrowed), ('Sharing', sharing)]:
        ratio = (b[2] - b[0]) / (b[3] - b[1])
        assert 2.9 < ratio < 3.1 and abs(b[2] - right) <= 4, f'{label} is {b}, {ratio:.2f} to 1, not 3 to 1 up to {right}'
        print('ok  ', f'{label} keeps its shape at {b}', flush=True)
    assert abs(narrowed[0] - left) <= 4, f'Narrowed starts at {narrowed[0]}, not {left}'
    # "Beside" is one line, wider than it is high; broken over two it is not.
    assert word and word[2] - word[0] > 1.5 * (word[3] - word[1]) and word[2] <= sharing[0], f'Beside at {word} has no room beside {sharing}'
    # max-height: 40px cuts both to one height; only the one with width: auto is narrowed for it.
    low, flat, dp = shown('Low'), shown('Flat'), density()
    for label, b, wide in [('Low', low, 120 * dp), ('Flat', flat, right - left)]:
        assert abs(b[3] - b[1] - 40 * dp) <= 4 and abs(b[2] - b[0] - wide) <= 4, f'{label} is {b}, not {wide:.0f} by {40 * dp:.0f}'
        print('ok  ', f'{label} is capped at {b}', flush=True)


def stops():
    """Automatic margins have no height to share in a column that only wraps its content: the page goes on right below."""
    middle, below = shown('Middle'), shown('Fade')
    middle = find('Middle')
    assert middle and 0 <= below[1] - middle[3] < 60 * density(), f'Fade at {below} does not follow Middle at {middle}'
    print('ok  ', f'Fade follows Middle at {middle}', flush=True)


def columns():
    """Three words in a column with a height of its own, the middle one with automatic margins: they fill it, evenly spaced."""
    for name, height in [('Tall', 200), ('Square', 160)]:
        shown(f'{name} foot')
        head, middle, foot = (find(f'{name} {part}') for part in ('head', 'middle', 'foot'))
        assert abs(foot[3] - head[1] - height * density()) <= 4, f'{name} goes from {head} to {foot}, not {height} high'
        assert abs(middle[1] - head[3] - foot[1] + middle[3]) <= 4, f'{name} middle at {middle} is not halfway from {head} to {foot}'
        print('ok  ', f'{name} column goes from {head[1]} to {foot[3]}', flush=True)


def places():
    """A followed link opens its page at the top, new or seen before; Back returns to where the reader was, further down than the other page goes."""
    left = shown('Next page')
    for time_ in ('first', 'second'):
        tap(find('Next page'))
        top = until(f'the page opens at its top the {time_} time', lambda: find('Second top'))
        for _ in range(2):
            shell('input', 'swipe', 1060, 1700, 1060, 700, 400)
        time.sleep(1)
        assert not find('Second top'), f'the page did not scroll from {top}'
        shell('input', 'keyevent', 'KEYCODE_BACK')
        back = until('Back returns to the link', lambda: find('Next page'))
        assert abs(back[1] - left[1]) <= 4, f'Back went to {back}, not {left}'


def centred():
    """Rows as wide as their content, centred: a growing word keeps its width, and a long label breaks inside the page."""
    left, _, right, _ = shown('Bevel')
    label = 'A label with more words than fit beside the mark on one line of a phone'
    shown(label)
    grows, long = find('Growing'), find(label)
    assert grows and grows[2] - grows[0] > 1.5 * (grows[3] - grows[1]), f'Growing is squeezed to {grows}'
    assert left - 4 <= long[0] and long[2] <= right + 4, f'the label at {long} leaves the page, {left} to {right}'
    print('ok  ', f'Growing is {grows}, the label {long}', flush=True)


def parts():
    """What an app's page does with a picture: it is shown once it loads, and a missing one is heard of too."""
    tap(shown('Parts page'))
    heard('late load true 60x20, lost error true 0x0')
    painted('parts', [('Late', 0.5, 0.5, (255, 200, 0))])
    # The bar's logo is an SVG background, its icon a mask in the bar's own white, open at the right, and the dot a ::before.
    bar, amber, green = (29, 42, 68), (255, 176, 0), (0, 255, 0)
    at = painted('bar', [('Tick', 0.25, 0.5, (255, 255, 255)), ('Tick', 0.75, 0.5, bar),
        ('Badge', 0.5, 0.5, (255, 0, 0)), ('Badge', 0.5, 0.2, (255, 255, 255)), ('Badge', 0.5, 0.8, (255, 255, 255))])
    y = sum(find('Tick')[1::2]) // 2
    row = {x: at(int(x * density()), y) for x in (18, 30, 98, 114, 128)}
    assert all(near(row[x], want) for x, want in zip(row, (bar, amber, amber, bar, green))), f'the bar is {row}'
    print('ok   the bar has its logo, its icon and its dot', flush=True)
    # The status bar goes on in the page's colour, and its icons are dark over it.
    at = pixels(shot('status'))
    height = int(re.search(r'type=statusBars frame=\[\d+,\d+\]\[\d+,(\d+)\]', shell('dumpsys', 'window')).group(1))
    dark = sum(max(at(x, y)) < 140 for x in range(0, 1080, 3) for y in range(0, height, 3))
    assert near(at(2, 2), (252, 250, 247), 3) and dark > 20, f'the status bar is {at(2, 2)} with {dark} dark points'
    print('ok   the status bar has the page\'s colour and dark icons', flush=True)
    # The heading for a screen reader is there, too small to see: at the page's top, so before it scrolls.
    heading = find('Prices')
    assert heading and heading[2] - heading[0] <= 8 and heading[3] - heading[1] <= 8, f'the heading for a screen reader is at {heading}'
    # A question opens by its summary, and the one of its name that was open closes.
    tap(find('▸ First question'))
    heard('q1 true, q2 false')
    assert find('First answer') and not find('Second answer')
    tap(shown('▸ Second question'))
    heard('q1 false, q2 true')
    assert find('Second answer') and not find('First answer')
    tap(shown('▾ Second question'))
    heard('q1 false, q2 false')
    # Centred text breaks into lines inside the page, which is 12 px in from each side.
    page, line = find('▸ First question'), find('▸ First question')[3] - find('▸ First question')[1]
    for start in ('A long centred', 'A second long', 'A third long'):
        label = next(n.get('text') for n in nodes() if n.get('text', '').startswith(start))
        b = find(label)
        assert page[0] - 4 <= b[0] and b[2] <= page[2] + 4 and b[3] - b[1] > 1.5 * line, f'{label!r} at {b} does not break inside {page}'
        print('ok  ', f'{start}... breaks into lines at {b}', flush=True)

    # A select's text stands in the middle of a box higher than its line.
    x0, y0, x1, y1 = shown('Size')
    at = pixels(shot('select'))
    inked = [y for y in range(y0, y1) if any(max(at(x, y)) < 100 for x in range(x0, x0 + 300))]
    assert inked and y1 - y0 > 60 * density() and abs(inked[0] + inked[-1] - y0 - y1) <= 8 * density(), f'the text is at {inked[:1]} to {inked[-1:]} in {y0} to {y1}'
    print('ok   the select has its text in the middle', flush=True)
    # Text for a screen reader is said and not drawn: the price shows once.
    price = shown('Price per month')
    assert next(n for n in nodes() if n.get('content-desc') == 'Price per month').get('text') in ('$ 25', '')
    print('ok  ', f'the price at {price} is drawn once', flush=True)
    # The panel opens at the window's foot over a scrim that dims the page and stays when the page would scroll; its
    # button and the scrim both shut it, and what was typed in it is the page's.
    shown('Filter')
    clear = pixels(shot('panel-closed'))(30, 300)
    for shut in ('Show results', 'scrim'):
        tap(find('Filter'))
        until('the panel opens', lambda: find('Filter by colour'))
        time.sleep(1)
        done, at = find('Show results'), pixels(shot('panel-open'))
        _, end = window()
        assert not find('Filter') and abs(end - done[3] - 20 * density()) <= 6, f'the panel ends at {done}, not at {end}'
        dim = at(30, 300)
        assert near(at(30, done[3] + 20), (255, 255, 255), 4) and near(dim, [v / 2 for v in clear], 8), f'the page is {dim} behind the panel, {clear} without'
        shell('input', 'swipe', 540, 1000, 540, 400, 300)
        assert find('Show results') == done, 'the panel moved with the page'
        if shut == 'scrim':
            shell('input', 'tap', 540, 400)
        else:
            tap(find('Word'))
            time.sleep(1.5)
            shell('input', 'text', 'blue')
            shell('input', 'keyevent', 'KEYCODE_BACK')
            time.sleep(1)
            tap(find(shut))
        until(f'the {shut} shuts the panel', lambda: find('Filter') and not find('Filter by colour'))
    # A link goes to its heading, 40 px under the window's top by its scroll margin; the page's own call centres the foot.
    top, end = window()
    tap(shown('To the terms'))
    until('the link goes to its heading', lambda: (b := find('The terms')) and abs(b[1] - top - 40 * density()) <= 6)
    # The bar holds to the window's top over what scrolls under it, and the note to its foot.
    time.sleep(1)
    tick, note, at = find('Tick'), find('A note at the foot'), pixels(shot('stuck'))
    assert tick and note and abs(sum(tick[1::2]) / 2 - top - 26 * density()) <= 4 and abs(end - note[3]) <= 4, f'the bar is at {tick}, the note at {note}'
    assert near(at(int(60 * density()), sum(tick[1::2]) // 2), amber), 'the bar has lost its logo'
    print('ok   the bar and the note stay in the window', flush=True)
    shell('input', 'keyevent', 'KEYCODE_BACK')
    tap(shown('To the foot'))
    until('the page scrolls its foot to the middle', lambda: (b := find('The foot')) and abs(b[1] + b[3] - top - end) <= 12)
    # A PDF the page read opens in the system's viewer (or the system says there is none), byte for byte.
    tap(shown('Read the paper'))
    until('the PDF is handed to the system', lambda: re.search(r'dat=content://dev\.pronto\.gallery\.documents/\S* typ=application/pdf|ChooserActivity', shell('dumpsys', 'activity', 'activities')))
    time.sleep(2)
    shot('pdf')
    kept = adb('exec-out', 'run-as', 'dev.pronto.gallery', 'find', 'cache/documents', '-type', 'f', '-exec', 'cat', '{}', '+')
    paper = (Path(__file__).parent / 'gallery/shell/img/paper.pdf').read_bytes()
    assert kept == paper, f'the viewer was given {len(kept)} bytes, not the {len(paper)} of the page'
    print('ok   the PDF has every byte', flush=True)


def type_in(label, text):
    tap(shown(label, down=False))
    time.sleep(1.5)
    shell('input', 'text', text)


shell('settings', 'put', 'secure', 'immersive_mode_confirmations', 'confirmed')  # Android's own tip covers a first full screen
shell('am', 'start', '-S', '-W', '-n', 'dev.pronto.gallery/.MainActivity')
heard('ready')
shapes()
stops()
columns()
places()
parts()
shell('am', 'start', '-S', '-W', '-n', 'dev.pronto.gallery/.MainActivity')
heard('ready')
views = shell('dumpsys', 'activity', 'top')
if sys.argv[2] == 'divkit':
    assert 'Div2View' in views
    shown('Photo')
    time.sleep(1)
    # The app's address does not exist, so a picture drawn came from the APK.
    painted('pictures', [('Photo', 0.5, 0.5, (255, 200, 0)), ('Tiles', 0.5, 0.5, (255, 200, 0))])
    sys.exit()
assert 'ReactTextView' in views and 'ReactEditText' in views and 'ReactImageView' in views and 'SceneView' in views
assert 'WebView{' not in views and 'Div2View' not in views
shot('page')
centred()

type_in('Name', 'augustaadabyron')
heard('name=augustaadaby')  # maxlength 12
type_in('Secret', 'hush')
heard('secret=hush')
assert not any(n.get('text') == 'hush' for n in nodes()), 'the password is on the screen'
assert [n for n in nodes() if n.get('content-desc') == 'Locked' or n.get('text') == 'fixed'][0].get('enabled') == 'false'
type_in('Note', 'liner')  # the page keeps four letters, in capitals
heard('note=LINE')
until('the field shows what the page made of it', lambda: any(n.get('content-desc') == 'Note' and n.get('text') == 'LINE' for n in nodes()))
shell('input', 'keyevent', 'KEYCODE_BACK')  # the keyboard
time.sleep(1)
shot('fields')
tap(shown('Colour', down=False))
tap(until('the options are shown', lambda: find('Blue')))
heard('colour=b')
until('the select shows its value', lambda: find('Blue'))
for label, said in [('Agree', 'agree=true'), ('One', 'one=true')]:
    tap(shown(label, down=False))
    heard(said)
assert [n for n in nodes() if n.get('content-desc') == 'Agree'][0].get('checked') == 'true'
tap(shown('Clear', down=False))
heard('cleared')
until('the page emptied the fields', lambda: not any(n.get('text') in ('augustaadaby', 'LINE') for n in nodes()))

line = 'These are the linked terms and old new words'
tap(shown(line, down=False), 0.2)
heard('terms')
for label, said in [('Menu', 'menu'), ('Hold', 'down up')]:
    x0, y0, x1, y1 = shown(label, down=False)
    x, y = (x0 + x1) // 2, (y0 + y1) // 2
    shell('input', 'swipe', x, y, x, y, 900)
    heard(said)

w = shown('Photo')
assert abs((w[2] - w[0]) / (w[3] - w[1]) - 3) < 0.1, f'the image lost its own 3:1: {w}'
blue, page = (26, 115, 232), (252, 250, 247)
at = painted('marks', [
    ('One', 0.5, 0.5, blue), ('One', 0.17, 0.5, page), ('One', 0.83, 0.5, page), ('One', 0.5, 0.17, page), ('One', 0.5, 0.83, page),
])
b = find('Agree')
assert any(near(at(x, y), (255, 255, 255)) for x in range(b[0] + 10, b[2] - 10) for y in range(b[1] + 10, b[3] - 10)), 'the box has no tick'
print('ok   the box has its tick', flush=True)
painted('paint', [
    ('Photo', 0.5, 0.5, (255, 200, 0)),
    ('Fade', 0.02, 0.5, (250, 0, 5)), ('Fade', 0.98, 0.5, (5, 0, 250)),
    ('Tiles', 0.5, 0.5, (255, 200, 0)),
    ('Stripes', 0.01, 0.5, (0, 0, 0)), ('Stripes', 0.07, 0.5, (255, 255, 255)),
    ('Bevel', 0.5, 0.04, (255, 255, 255)), ('Bevel', 0.5, 0.5, (128, 128, 128)), ('Bevel', 0.5, 0.96, (0, 0, 0)),
])
for _ in range(3):
    shell('input', 'swipe', 1060, 1700, 1060, 700, 400)
time.sleep(1)
card = find('Shadow and corners')
at = pixels(shot('scene'))
# The scene is the last thing on the page, under the card: its corner is the background, its middle the cube.
corner, middle = at(60, card[3] + 60), at(540, card[3] + 190)
assert near(corner, (16, 48, 80), 12), f'the scene background is {corner}'
assert middle[0] > 2 * middle[2] and middle[0] > 90, f'the cube is {middle}'
print('ok   the scene draws its cube', corner, middle, flush=True)

for _ in range(4):
    shell('input', 'swipe', 1060, 900, 1060, 2000, 300)
tap(shown('Full', down=False))
heard('full')
dock = until('the fixed layer is drawn', lambda: find('Dock'))
time.sleep(1)
at = pixels(shot('fullscreen'))
assert near(at(1000, 2390), (255, 0, 255)), f'the bottom edge is {at(1000, 2390)}, not the dock'
print('ok   the page has the whole screen, its layer at the bottom', flush=True)

shell('am', 'start', '-S', '-W', '-n', 'dev.pronto.gallery/.MainActivity')
heard('ready')
tap(shown('Out', down=False))
until('another origin left for the browser', lambda: 'dat=https://example.com/' in shell('dumpsys', 'activity', 'activities'))
