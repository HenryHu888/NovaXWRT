#!/usr/bin/env python3
"""Historical Bootstrap shell for comparison ONLY. No template or RPC emulation."""
import contextlib
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[2]
src = Path(sys.argv[1]).resolve()
out = Path(sys.argv[2]).resolve()
out.mkdir(parents=True, exist_ok=True)
baseline = 'fadbb2c8d9608616b0dfdb54b718d818b881ac2f'
bootstrap = src / 'luci/themes/luci-theme-bootstrap/htdocs/luci-static/bootstrap'


@contextlib.contextmanager
def serve(directory):
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    server = subprocess.Popen([sys.executable, 'tests/preview.py', '--port', str(port),
                               '--bootstrap', str(bootstrap)], cwd=directory)
    try:
        for _ in range(50):
            if server.poll() is not None:
                raise RuntimeError('preview exited')
            try:
                with socket.create_connection(('127.0.0.1', port), timeout=.1):
                    break
            except OSError:
                time.sleep(.05)
        else:
            raise TimeoutError('preview did not start')
        yield f'http://127.0.0.1:{port}/'
    finally:
        server.terminate()
        server.wait(timeout=5)


with tempfile.TemporaryDirectory() as old, sync_playwright() as pw:
    tree = subprocess.check_output(['git', 'archive', baseline, 'luci', 'packages',
                                    'tests/preview.html', 'tests/preview.py'], cwd=root)
    subprocess.run(['tar', 'xf', '-'], cwd=old, input=tree, check=True)
    browser = pw.chromium.launch(channel='chrome', args=['--disable-background-networking'])
    for directory, before in [(old, True), (root, False)]:
        with serve(directory) as origin:
            for width in [1360, 390]:
                for view in ['overview', 'setup', 'fan', 'dns']:
                    page = browser.new_page(viewport={'width': width, 'height': 900 if width>720 else 844},
                                            locale='zh-CN', color_scheme='light', has_touch=width<720)
                    page.route('**/*', lambda r: r.continue_() if r.request.url.startswith(origin) else r.abort())
                    page.goto(origin + '?view=' + view)
                    page.locator('#view .nx' if before else '#view .nx-app').first.wait_for(timeout=3700)
                    page.wait_for_timeout(200)
                    if before and width == 1360:
                        page.screenshot(path=str(out / ('legacy-' + view + '-desktop-light.png')))
                    if not before:
                        assert page.evaluate('document.documentElement.scrollWidth') <= width, (view, width)
                        if view == 'setup':
                            page.locator('#nx-wan_mode').select_option('pppoe')
                            assert page.locator('#nx-pppoe_user').is_visible()
                    page.close()
    browser.close()
print('PASS Bootstrap shell comparison and fallback')
