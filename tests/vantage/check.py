#!/usr/bin/env python3
"""Exercise only loopback pages with fixed, synthetic fixtures."""
import argparse
import contextlib
import json
import os
import re
import subprocess
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

HERE = Path(__file__).resolve().parent
AUDIT = (HERE / 'audit.js').read_text()
SCREENS = [('desktop', 1360, 900), ('phone', 390, 844)]
GENERIC = ['login', 'dashboard', 'interfaces', 'wireless', 'dhcp', 'system']
PROJECT = ['home', 'setup', 'fan', 'dns', 'overrides', 'whitelist', 'forwards', 'mosdns', 'passwall']
errors = []
results = {}
origins = {}


@contextlib.contextmanager
def site(*flags):
    server = subprocess.Popen(['node', str(HERE / 'preview.js'), str(opts.sources), *flags],
                              env=dict(os.environ, PORT='0'), text=True, stdout=subprocess.PIPE)
    try:
        origin = server.stdout.readline().split()[0]
        assert re.fullmatch(r'http://127\.0\.0\.1:\d+', origin)
        yield origin
    finally:
        server.terminate()
        server.wait(timeout=5)


@contextlib.contextmanager
def visit(site_name, slug, size, mode, motion='no-preference'):
    viewport, width, height = size
    origin = origins[site_name]
    page = browser.new_page(viewport={'width': width, 'height': height},
                            has_touch=viewport == 'phone', color_scheme=mode,
                            reduced_motion=motion, locale='zh-CN', timezone_id='Asia/Shanghai',
                            service_workers='block', accept_downloads=False)
    page.set_default_timeout(6200)
    key = f'{site_name}/{slug}/{viewport}/{mode}'
    remote = []
    def local(route):
        if route.request.url.startswith(origin + '/'):
            route.continue_()
        else:
            remote.append('external request')
            route.abort()
    page.route('**/*', local)
    page.on('pageerror', lambda e: errors.append(key + ': JS ' + str(e).splitlines()[0][:100]))
    page.on('response', lambda r: errors.append(key + ': HTTP ' + str(r.status) + ' ' + r.url.split('?')[0].removeprefix(origin))
            if r.status >= 400 else None)
    try:
        page.goto(origin + '/' + (slug.removeprefix('home') if slug.partition('?')[0] == 'home' else slug))
        if slug.startswith('login'):
            page.locator('#luci_password').wait_for()
        else:
            page.locator('#vt-rail .vt-rail-link').first.wait_for()
            page.wait_for_function("""() => document.querySelector('#view > :not(.spinning, script)')
                && !document.querySelector('#view > .spinning')""")
        page.wait_for_timeout(380)
        resources = page.evaluate("performance.getEntriesByType('resource').map(e => new URL(e.name).pathname)")
        assert '/luci-static/vantage/vantage.css' in resources
        if slug.split('?')[0] in ['', 'home', 'setup', 'fan', 'dns', 'overrides', 'forwards', 'whitelist', 'devices']:
            assert '/luci-static/resources/novax.css' in resources
            page.locator('#view .nx-app').wait_for()
        else:
            assert not any('novax.' in r for r in resources)
        if site_name == 'project':
            assert 'XWRT' in page.title()
            assert page.locator('img[alt="XWRT"]').first.evaluate('(img) => img.complete && img.naturalWidth > 0')
        if site_name in ['stock', 'before']:
            assert not page.locator('.nx-app').count()
            assert 'XWRT' not in page.locator('body').inner_text()
        assert 'ReferenceError' not in page.locator('body').inner_text()
        yield page
    finally:
        if remote:
            errors.append(key + ': non-loopback request blocked')
        page.close()


def capture(page, name, before=False, full=False):
    page.wait_for_timeout(230)
    values = page.evaluate(AUDIT)
    values['viewport'] = page.viewport_size
    results[name] = values
    if not before:
        if values['violations'] or values['gradients']:
            errors.append(name + ': ' + str(values['violations'][:8]) + ' SVG gradients ' + str(values['gradients']))
        if values['width'] > page.viewport_size['width']:
            errors.append(name + ': horizontal page overflow ' + str(values['width']))
        if values['mode'] != ('true' if name.endswith('-dark') else 'false'):
            errors.append(name + ': mode ' + str(values['mode']))
        if name.startswith(('login-', 'setup-', 'fan-', 'dns-', 'system-', 'interfaces-', 'passwall-', 'dashboard-', 'devices-', 'width-')):
            touch = page.viewport_size['width'] < 720
            for key, samples in values['controls'].items():
                if not re.search(r':(password|text|number|search|select-one|submit|button)$', key):
                    continue
                want = '44px' if touch else '40px'
                font = '16px' if touch and not key.endswith((':button', ':submit')) else '14px'
                for sample in samples:
                    if sample.split()[:2] != [want, font]:
                        errors.append(name + ': ' + key + ' ' + sample)
    if not opts.no_shots:
        # A long screenshot in a fixed-height viewport would put LuCI's fixed
        # phone navigation over the middle of the form. Expand for the image
        # only. Measure and exercise the real viewport before and afterwards.
        original = page.viewport_size
        if full:
            height, y = page.evaluate('[document.documentElement.scrollHeight, scrollY]')
            page.set_viewport_size(dict(original, height=height))
            page.evaluate("window.scrollTo({top:0, behavior:'instant'})")
            page.wait_for_timeout(160)
        page.screenshot(path=str(opts.out / (name + '.png')), animations='disabled')
        if full:
            page.set_viewport_size(original)
            page.evaluate("top => window.scrollTo({top, behavior:'instant'})", y)
    print(name, flush=True)


def onboarding():
    desktop, phone = SCREENS
    compact = ('phone', 320, 740)
    with visit('project', 'setup?setupBusy=1', desktop, 'light') as page:
        expect(page.locator('.nx-setup input, .nx-setup select, .nx-foot')).to_have_count(0)
        expect(page.locator('#nx-wifi_profile')).to_have_value('split')
        expect(page.get_by_role('button', name='跳过向导')).to_be_enabled()
    with visit('project', 'setup?done&setupBusy=3', phone, 'dark') as page:
        retry = page.get_by_role('button', name='重试', exact=True)
        expect(retry).to_be_disabled()
        expect(retry).to_be_enabled(timeout=7000)
        expect(page.locator('.nx-setup input, .nx-setup select, .nx-foot')).to_have_count(0)
        capture(page, 'setup-read-error-phone-dark')
        retry.click()
        expect(page.locator('#nx-wifi_profile')).to_have_value('keep')
        expect(page.locator('#nx-wan_mode option[value=bypass]')).to_have_count(0)
        expect(page.get_by_role('button', name='跳过向导')).to_have_count(0)
    with visit('project', 'setup?done&fixed&x86', desktop, 'light') as page:
        expect(page.locator('#nx-static_dns')).to_have_value('192.0.2.53 192.0.2.54')
        capture(page, 'setup-dns-desktop-light')
        page.locator('.nx-foot .nx-primary').click()
        expect(page.locator('.nx-steps [aria-current]')).to_contain_text('重新连接')
    for scenario, text in [('radio_off', '无线尚未开启'), ('empty', '未发现'), ('scan_timeout', '扫描超时'), ('scan_failed', '扫描失败')]:
        with visit('project', 'setup?scan=' + scenario, compact, 'dark', 'reduce') as page:
            page.locator('#nx-wan_mode').select_option('wisp')
            button = page.get_by_role('button', name='扫描网络')
            button.click()
            expect(page.get_by_text(text)).to_be_visible()
            expect(button).to_be_enabled()
            expect(page.locator('#nx-wisp_ssid')).to_be_editable()
            capture(page, 'setup-' + scenario + '-compact-dark', full=True)
    with visit('project', 'setup?done&mlo', phone, 'light') as page:
        page.locator('#nx-wan_mode').select_option('wisp')
        page.get_by_role('button', name='扫描网络').click()
        page.locator('#nx-scan').select_option('0')
        expect(page.locator('#nx-wisp_ssid')).to_have_value('Lab')
        expect(page.locator('#nx-wisp_radio')).to_have_value('radio1')
        page.locator('.nx-foot .nx-primary').click()
        expect(page.locator('#nx-wifi_profile')).to_be_focused()
        capture(page, 'setup-relay-phone-light', full=True)
    with visit('project', 'setup?done&import=concurrent#subscription', phone, 'dark') as page:
        page.get_by_text('检查网络', exact=True).click()
        for invalid in ['https://example.invalid/a b', 'http://example.invalid/s', 'https://example.invalid/'.ljust(2049, 's')]:
            page.locator('#nx-url').fill(invalid)
            page.get_by_text('导入并启用', exact=True).click()
            expect(page.locator('#nx-url')).to_have_attribute('aria-invalid', 'true')
        page.locator('#nx-url').fill('https://sub.example.invalid/api/v1/client/subscribe?q=s%20s&sig='.ljust(2048, 's'))
        page.get_by_text('导入并启用', exact=True).click()
        expect(page.locator('.nx-error')).to_contain_text('检测到其他更改')
        assert not page.locator('#nx-url').count()
        capture(page, 'setup-concurrent-phone-dark')
    # An import can publish enabled=1 before its service check commits or rolls back.
    for size, mode, result in [(desktop, 'light', 'enabled'), (phone, 'dark', 'start_failed')]:
        with visit('project', 'setup?done&setupBusy=1&resume=' + result + '#subscription', size, mode) as page:
            page.reload()
            status = page.locator('.nx-short .nx-muted')
            expect(status).to_contain_text('等待后台任务')
            expect(page.locator('.nx-short button:visible')).to_have_count(0)
            if result == 'enabled':
                expect(status).to_contain_text('导入节点数 3')
            else:
                expect(page.locator('.nx-error')).to_contain_text('代理未通过检查')
                page.get_by_role('button', name='重新检查').dblclick()
                page.locator('#nx-url').fill('https://example.invalid/synthetic')
                page.get_by_role('button', name='导入并启用').dblclick()
                expect(status).to_contain_text('导入节点数 3')


def toggles():
    for screen in [SCREENS[0], ('phone', 320, 740), ('phone', 360, 800), SCREENS[1]]:
        kind, width, _ = screen
        if opts.viewport and kind != opts.viewport:
            continue

        def press(control, touch=kind == 'phone'):
            control.evaluate("el => el.scrollIntoView({block:'center', behavior:'instant'})")
            control.tap() if touch else control.click()

        for mode in ('light', 'dark'):
            for slug in ['fan', 'setup', 'dns']:
                with visit('project', slug, screen, mode) as page:
                    if slug == 'setup':
                        page.locator('#nx-wan_mode').select_option('wisp')
                        press(page.locator('.nx-wireless summary'))
                    name = f'{slug}-toggle-{width}-{mode}'
                    capture(page, name)
                    assert len(results[name]['toggles']) == (3 if slug == 'dns' else 1), name
                    if slug == 'dns':
                        boxes = page.locator('.nx-dns input[type=checkbox]:visible')
                        press(boxes.first)
                        expect(boxes).to_have_count(1)
                        press(boxes.first)
                        expect(boxes).to_have_count(3)
                        continue
                    box = page.locator('.nx-toggle input')
                    checked = box.is_checked()
                    press(page.locator('.nx-toggle > label'))
                    expect(box).to_be_checked(checked=not checked)
                    if slug == 'fan':
                        expect(page.locator('#nx-mode')).to_be_disabled()
                    else:
                        expect(page.locator('#nx-wifi_iot_ssid')).to_be_visible()
                    press(box)
                    expect(box).to_be_checked(checked=checked)
                    if slug == 'fan':
                        press(page.locator('.nx-fan summary'))
                        expect(page.locator('#nx-hysteresis')).to_be_visible()
                        capture(page, f'fan-expanded-{width}-{mode}', full=True)


def matrix():
    for viewport, width, height in SCREENS:
        if opts.viewport and viewport != opts.viewport:
            continue
        for mode in ('light', 'dark'):
            for slug in GENERIC + PROJECT:
                site_name = 'stock' if slug in GENERIC else 'project'
                with visit(site_name, slug, (viewport, width, height), mode) as page:
                    if slug == 'dashboard':
                        page.locator('.vt-app .vt-tile:visible').first.wait_for()
                    capture(page, f'{slug}-{viewport}-{mode}')
                    if slug == 'setup' and viewport == 'phone':
                        capture(page, f'setup-full-phone-{mode}', full=True)
                if slug in ['login', 'dashboard', 'interfaces'] and mode == ('light' if viewport == 'desktop' else 'dark'):
                    with visit('before', slug, (viewport, width, height), mode) as page:
                        capture(page, f'before-{slug}-{viewport}-{mode}', before=True)


def actions():
    desktop, phone = SCREENS
    for screen in SCREENS:
        for mode in ('light', 'dark'):
            with visit('project', 'login', screen, mode) as page:
                mark = page.locator('img.vt-login-mark[alt="XWRT"]')
                expect(mark).to_be_visible()
                mark.evaluate('img => img.decode()')
                expect(page).to_have_title(re.compile(r'XWRT$'))
                capture(page, f'xwrt-login-{screen[0]}-{mode}')
    for slug, count in [('home?x86', 2), ('home?nofan', 3), ('home?waiting', 4)]:
        with visit('project', slug, desktop, 'dark') as page:
            expect(page.locator('.nx-launch a')).to_have_count(count)
            expect(page.locator('.nx-launch a[href$="/fanctrl"]')).to_have_count(int(count == 4))
            if count == 4:
                expect(page.locator('.nx-summary')).to_contain_text('等待代理')
                counters = page.get_by_role('button', name='读取计数', exact=True)
                counters.click()
                expect(page.locator('.nx-summary')).to_contain_text('PPE0 41 · PPE1 23')
                refresh = page.locator('#view').get_by_role('button', name='刷新', exact=True)
                refresh.click()
                expect(refresh).to_be_enabled()
                expect(page.locator('.nx-summary')).to_contain_text('PPE0 41 · PPE1 23')
            if count == 2:
                expect(page.locator('.nx-summary')).not_to_contain_text('硬件绑定数')
                capture(page, 'xwrt-home-x86-dark')
    with visit('stock', 'interfaces', ('desktop', 1920, 1080), 'dark') as page:
        capture(page, 'interfaces-wide-dark')
    with visit('stock', 'login?error', phone, 'dark') as page:
        expect(page.locator('.vt-login-error')).to_be_visible()
        expect(page.locator('#luci_password')).to_be_focused()
        capture(page, 'login-error-phone-dark')
        page.locator('.vt-login-submit').click()
        page.locator('#vt-rail').wait_for()
    with visit('stock', 'interfaces', desktop, 'light') as page:
        button = page.locator('.cbi-button-edit').first
        initial = button.evaluate("el=>getComputedStyle(el).backgroundColor")
        button.hover()
        page.wait_for_timeout(240)
        assert initial != button.evaluate("el=>getComputedStyle(el).backgroundColor")
        page.keyboard.press('Tab')
        button.focus()
        page.wait_for_timeout(220)
        assert button.evaluate("el=>el.matches(':focus-visible') && getComputedStyle(el).backgroundColor !== getComputedStyle(el).color")
        capture(page, 'keyboard-desktop-light')
        page.locator('#vt-rail-pin').click()
        expect(page.locator('html')).to_have_attribute('data-rail', 'pinned')
        capture(page, 'navigation-desktop-light')
        page.locator('#vt-search-btn').click()
        page.locator('.vt-pal-input').fill('网络')
        capture(page, 'search-desktop-light')
        page.keyboard.press('Escape')
        page.locator('#vt-look').click()
        page.locator('.vt-appearance').wait_for()
        capture(page, 'preferences-desktop-light')
        page.keyboard.press('Escape')
        page.locator('#vt-theme').click()
        expect(page.locator('html')).to_have_attribute('data-darkmode','true')
        page.locator('.cbi-button-edit').first.click()
        page.locator('.modal .cbi-value').first.wait_for()
        capture(page, 'interface-dialog-desktop-dark')
    with visit('stock', 'dhcp', phone, 'dark') as page:
        page.locator('.cbi-button-edit').first.click()
        page.locator('.modal .cbi-value').first.wait_for()
        capture(page, 'lease-dialog-phone-dark')
    with visit('project', 'setup', desktop, 'light') as page:
        page.locator('#nx-wan_mode').select_option('pppoe')
        expect(page.locator('#nx-pppoe_user')).to_be_visible()
        page.locator('#nx-wan_mode').select_option('dhcp')
        expect(page.locator('#nx-pppoe_user')).to_be_hidden()
        page.locator('.nx-section summary').click()
        expect(page.locator('#nx-wifi_iot_enabled')).to_be_visible()
        page.locator('#nx-wifi_iot_enabled').check()
        expect(page.locator('#nx-wifi_iot_ssid')).to_be_visible()
        before_y = page.locator('#nx-wan_mode').bounding_box()['y']
        capture(page, 'setup-options-desktop-light')
        page.locator('#nx-wifi_iot_enabled').uncheck()
        page.locator('.nx-section summary').click()
        page.wait_for_timeout(260)
        assert abs(page.locator('#nx-wan_mode').bounding_box()['y'] - before_y) < 1
        page.locator('.nx-foot .nx-primary').click()
        expect(page.locator('#nx-admin_password')).to_have_attribute('aria-invalid','true')
        expect(page.locator('#nx-admin_password')).to_be_focused()
        capture(page, 'setup-error-desktop-light')
        for field in ['admin_password', 'confirm', 'wifi_password']:
            page.locator('#nx-' + field).fill('example-synthetic')
        page.locator('#nx-country').select_option('CN')
        page.locator('.nx-foot .nx-primary').click()
        expect(page.locator('.nx-steps [aria-current]')).to_contain_text('重新连接')
        capture(page, 'reconnect-desktop-light')
        expect(page.locator('.nx-steps [aria-current]')).to_contain_text('订阅', timeout=9500)
        page.get_by_text('检查网络', exact=True).click()
        page.locator('#nx-url').wait_for()
        capture(page, 'subscription-desktop-light')
        page.locator('#nx-url').fill('https://example.invalid/synthetic')
        page.get_by_text('导入并启用', exact=True).click()
        expect(page.locator('.nx-short .nx-muted')).to_contain_text('3')
        capture(page, 'subscription-success-desktop-light')
    with visit('project', 'setup?done', phone, 'dark') as page:
        page.locator('.nx-foot .nx-primary').click()
        expect(page.locator('.nx-steps [aria-current]')).to_contain_text('重新连接')
        capture(page, 'reconnect-phone-dark')
    for scenario in ['offline', 'fail']:
        with visit('project', 'setup?done&' + scenario + '#subscription', phone, 'dark') as page:
            page.get_by_text('检查网络', exact=True).click()
            if scenario == 'fail':
                page.locator('#nx-url').wait_for()
                capture(page, 'subscription-phone-dark')
                page.locator('#nx-url').fill('https://example.invalid/synthetic')
                page.get_by_text('导入并启用', exact=True).click()
            expect(page.locator('.nx-error')).to_be_visible()
            assert not page.locator('#nx-url').count()
            capture(page, 'subscription-' + scenario + '-phone-dark')
    with visit('project', 'setup?done&x86', phone, 'light', 'reduce') as page:
        assert not page.locator('#nx-wifi_profile').count()
        page.locator('#nx-wan_mode').select_option('bypass')
        expect(page.locator('#nx-bypass_ip')).to_be_visible()
        capture(page, 'setup-x86-phone-light')
    with visit('project', 'fan', desktop, 'dark') as page:
        page.locator('#nx-enabled').click()
        expect(page.locator('#nx-mode')).to_be_disabled()
        capture(page, 'fan-disabled-desktop-dark')
        page.locator('#nx-enabled').click()
        page.locator('#nx-mode').select_option('manual')
        page.get_by_text('60%', exact=True).click()
        expect(page.locator('#nx-manual_percent')).to_have_value('60')
        page.locator('summary').first.click()
        page.locator('#nx-hysteresis').wait_for()
        capture(page, 'fan-manual-desktop-dark')
        page.locator('.nx-submit button').click()
        expect(page.locator('.nx-notice')).to_contain_text('已保存')
        capture(page, 'fan-saved-desktop-dark')
    with visit('project', 'fan?pwmerror', phone, 'dark') as page:
        expect(page.locator('.nx-critical')).to_contain_text('风扇控制失败')
    with visit('project', 'fan?safety', phone, 'light') as page:
        expect(page.locator('.nx-critical')).to_be_visible()
        capture(page, 'fan-safe-phone-light')
    with visit('project', 'forwards', desktop, 'light') as page:
        page.locator('#view .cbi-button-edit').first.click()
        modal = page.locator('.modal')
        modal.locator('select[id$=".target_type"]').select_option('custom')
        url = modal.locator('input[id$=".upstream"]')
        ip = modal.locator('input[id$=".dial_ip"]')
        for upstream, address, valid in [
                ('udp://192.0.2.1', '', False),
                ('https://192.0.2.1:65536/dns-query', '', False),
                ('https://192.0.2.1/xyz%a', '', False),
                ('https://DoH.Example.net/dns-query', '', False),
                ('https://DoH.Example.net/dns-query', '192.0.2.53', True),
                ('https://[3fff::1]:443/dns-query', '', True)]:
            ip.fill(address)
            url.fill(upstream)
            url.press('Tab')
            expect(modal.locator('.cbi-input-invalid')).to_have_count(0 if valid else 1)
        capture(page, 'forwards-https-desktop-light')
        modal.locator('button.cbi-button-positive').click()
        expect(modal).not_to_be_visible()
    with visit('project', '?waiting', desktop, 'light') as page:
        expect(page.locator('.nx-summary')).to_contain_text('等待代理')
        expect(page.locator('.nx-title .nx-icon')).to_have_count(0)
    with visit('project', 'dns', desktop, 'light') as page:
        toggles = page.locator('.cbi-section-node input[type=checkbox]:visible')
        expect(toggles).to_have_count(3)
        toggles.first.click()
        expect(toggles).to_have_count(1)
        toggles.first.click()
        expect(toggles).to_have_count(3)
        page.locator('.nx-tools button').click()
        expect(page.locator('#nx-domain')).to_have_attribute('aria-invalid', 'true')
        capture(page, 'dns-error-desktop-light')
        page.locator('#nx-domain').fill('example.org')
        page.locator('.nx-tools button').click()
        expect(page.locator('pre[aria-live]')).to_contain_text('2001:db8')
        page.locator('.nx-sets summary').first.click()
        capture(page, 'dns-query-desktop-light')
        seen = []
        def uci_methods(request):
            if request.method != 'POST' or '/ubus/' not in request.url:
                return
            body = request.post_data_json
            for call in body if isinstance(body, list) else [body]:
                params = call.get('params', [])
                if len(params) >= 3 and params[1] == 'uci':
                    seen.append(params[2])
        page.on('request', uci_methods)
        toggles.last.click()
        page.locator('.cbi-page-actions .cbi-button-save').click()
        page.wait_for_timeout(400)
        capture(page, 'dns-save-desktop-light')
        assert 'set' in seen, 'form.save must submit a simulated UCI edit'
    with visit('project', 'mosdns', phone, 'light') as page:
        page.locator('.cbi-tabmenu a').nth(1).click()
        capture(page, 'mosdns-advanced-phone-light')
    with visit('project', 'passwall', phone, 'dark') as page:
        page.locator('.vt-acts-more').first.click()
        page.locator('.vt-actmenu-item').first.wait_for()
        capture(page, 'node-menu-phone-dark')
    with visit('project', '?noPassword&recovery', desktop, 'light') as page:
        expect(page.locator('.alert-message[role=alert]')).to_have_count(2)
        capture(page, 'warnings-desktop-light')
    with visit('project', 'setup?noPassword', phone, 'dark') as page:
        expect(page.locator('.alert-message[role=alert]')).to_have_count(0)
    for slug in ['home', 'setup', 'fan', 'dns', 'overrides', 'mosdns', 'passwall']:
        with visit('project', slug, ('phone', 320, 740), 'dark', 'reduce') as page:
            capture(page, slug + '-compact-dark')


def devices():
    """Run the six feature scenarios in real LuCI views, with loopback RPC only."""
    for screen in SCREENS:
        viewport = screen[0]
        if opts.viewport and opts.viewport != viewport:
            continue
        def button(name):
            return page.get_by_role('button', name=name, exact=True)

        def field_metrics(locator):
            return locator.evaluate("""el => {
                const c = getComputedStyle(el);
                return [c.height, c.fontSize, c.fontWeight, c.lineHeight, c.paddingInlineStart, c.borderRadius];
            }""")

        def focus(locator):
            page.keyboard.press('Tab')
            locator.focus()
            page.wait_for_timeout(240)
            assert locator.evaluate("""el => {
                if (!el.matches(':focus-visible')) return false;
                const c = getComputedStyle(el);
                const probe = document.createElement('span');
                probe.style.background = 'var(--v-key)';
                probe.style.color = 'var(--v-key-ink)';
                el.parentNode.append(probe);
                const k = getComputedStyle(probe);
                const good = c.color !== c.backgroundColor && k.color === c.color && k.backgroundColor === c.backgroundColor;
                probe.remove();
                return good;
            }"""), 'keyboard focus must use a filled, contrasting surface'

        for mode in ('light', 'dark'):
            suffix = '-' + viewport + '-' + mode
            with visit('project', 'devices?restore', screen, mode) as page:
                search = page.get_by_label('搜索设备', exact=True)
                filter_by = page.get_by_label('筛选设备', exact=True)
                expected = field_metrics(filter_by)
                assert field_metrics(search) == expected
                capture(page, 'devices-list' + suffix)
                search.fill('192.0.2.17')
                expect(page.locator('.nd-name')).to_have_count(2)
                filter_by.select_option('online')
                expect(page.locator('.nd-name')).to_have_count(1)
                button('书房工作站').click()
                panel = page.locator('.nd-more:not([hidden])')
                expect(panel).to_contain_text('2001:db8:0:1::17')
                expect(panel).to_contain_text('NDP')
                expect(panel).to_contain_text('ARP')
                assert 'DHCP' not in panel.inner_text()
                capture(page, 'devices-static' + suffix, full=True)
                search.fill('')
                filter_by.select_option('all')
                focus(button('随身手机'))
                page.keyboard.press('Enter')
                expect(button('随身手机')).to_have_attribute('aria-expanded', 'true')
                expect(panel).to_contain_text('MLO 链路')
                if mode == 'dark':
                    # Interruption must not leave the wrong row visible or lose focus.
                    page.keyboard.press('Enter')
                    page.keyboard.press('Enter')
                    expect(button('随身手机')).to_be_focused()
                    expect(panel).to_have_count(1)
                for value in ('IAID 42', '采样间无增量', '32,000 B', '主 LAN', 'IPv4 新连接', 'IPv6 白名单', '系统 DNS'):
                    expect(panel).to_contain_text(value)
                choice = page.get_by_label('此设备分流', exact=True)
                assert field_metrics(choice) == expected
                expect(choice).to_have_value('edge')
                capture(page, 'devices-links' + suffix, full=True)
                button('影音线路').click()
                expect(choice).to_be_focused()
                focus(choice)
                capture(page, 'devices-focus' + suffix)
                choice.select_option('route')
                expect(panel).to_contain_text('应用将重载')
                button('应用策略').click()
                expect(panel.locator('.nd-result')).to_contain_text('已应用')
                expect(choice).to_have_value('route')
                choice.select_option('direct')
                button('应用策略').click()
                expect(panel.locator('.nd-result')).to_contain_text('恢复原配置')
                expect(choice).to_have_value('route')
                expect(page.locator('.nd-summary').filter(has_text='书房工作站').locator('.nd-choice')).to_have_text('直连')
                capture(page, 'devices-restore' + suffix)
                button('恢复继承').click()
                button('应用策略').click()
                expect(panel.locator('.nd-result')).to_contain_text('已应用')
                expect(choice).to_have_value('inherit')
                button('命名').click()
                alias = page.get_by_label('设备备注', exact=True)
                expect(alias).to_be_focused()
                assert field_metrics(alias) == expected
                label = '测试终端 <b>甲</b>'
                alias.fill(label)
                button('保存名称').click()
                button(label).wait_for()
                expect(button(label).locator('b')).to_have_count(0)
            with visit('project', 'setup?done', screen, mode) as page:
                band = page.locator('#nx-wifi_width')
                for field in ('wan_mode', 'wifi_profile', 'wifi_width'):
                    assert field_metrics(page.locator('#nx-' + field)) == expected, field
                expect(band).to_have_value('keep')
                state = page.locator('#nx-width-state')
                expect(state).to_contain_text('EHT160')
                expect(state).to_contain_text('EHT80')
                band.select_option('auto')
                focus(band)
                capture(page, 'width-auto' + suffix, full=True)
                button('仅应用带宽').click()
                expect(state).to_contain_text('信道繁忙')
                expect(band).to_have_value('keep')
                if mode == 'light':
                    capture(page, 'width-busy' + suffix)
                band.select_option('80')
                capture(page, 'width-manual' + suffix, full=True)
                button('仅应用带宽').click()
                expect(state).to_contain_text('手动上限')
                page.locator('#nx-wifi_profile').select_option('split')
                band.select_option('160')
                expect(button('仅应用带宽')).to_have_count(0)
                page.locator('#nx-wan_mode').select_option('wisp')
                expect(page.locator('#nx-wifi_profile option[value=mlo]')).to_be_disabled()
                if mode == 'dark':
                    capture(page, 'width-relay' + suffix, full=True)
    with visit('project', 'devices?readonly', SCREENS[0], 'light') as page:
        page.get_by_role('button', name='随身手机').click()
        expect(page.locator('.nd-policy select,.nd-heading button')).to_have_count(0)
        refresh = page.locator('.nx-devices').get_by_role('button', name='刷新', exact=True)
        def listing(request):
            return 'luci.novax_devices' in (request.post_data or '') and '"list"' in request.post_data
        requests = []
        page.on('request', lambda request: requests.append(1) if listing(request) else None)
        page.evaluate("Object.defineProperty(document, 'hidden', {value: true, configurable: true})")
        refresh.click()
        page.wait_for_timeout(300)
        assert not requests
        page.evaluate('delete document.hidden')
        with page.expect_request(listing):
            refresh.click()
    with visit('project', 'devices?absent', ('phone', 320, 740), 'dark', 'reduce') as page:
        expect(page.locator('.nd-note')).to_contain_text('未安装 PassWall')
        page.get_by_role('button', name='书房工作站').click()
        expect(page.locator('.nd-policy select')).to_have_count(0)
        assert page.locator('.nd-more:not([hidden]) .nd-reveal').evaluate("e => !e.getAnimations().length")
        capture(page, 'devices-compact-dark', full=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('sources', type=Path)
    parser.add_argument('out', type=Path)
    parser.add_argument('--channel', default='chrome')
    parser.add_argument('--dev', action='store_true')
    parser.add_argument('--viewport', choices=['desktop', 'phone'])
    parser.add_argument('--no-shots', action='store_true')
    parser.add_argument('--part', choices=['matrix', 'actions', 'devices', 'onboarding', 'toggles', 'all'], default='all')
    opts = parser.parse_args()
    opts.out.mkdir(exist_ok=True, parents=True)
    with contextlib.ExitStack() as stack:
        for name, flags in [('before', ['--stock','--before']), ('stock',['--stock']), ('project',[])]:
            if opts.part in ('onboarding', 'toggles') and name != 'project':
                continue
            origins[name] = stack.enter_context(site(*flags, *(['--dev'] if opts.dev else [])))
        pw = stack.enter_context(sync_playwright())
        browser = pw.chromium.launch(channel=opts.channel if opts.channel != 'bundled' else None,
                                     headless=True, args=['--disable-background-networking'])
        stack.callback(browser.close)
        try:
            if opts.part == 'onboarding':
                onboarding()
            if opts.part in ('toggles', 'all'):
                toggles()
            if opts.part in ('matrix', 'all'):
                matrix()
            if opts.part in ('actions', 'all'):
                actions()
            if opts.part in ('devices', 'all'):
                devices()
        except Exception as exc:
            print('ERROR', str(exc)[:280], flush=True)
            raise
        finally:
            (opts.out / 'computed.json').write_text(json.dumps(results, ensure_ascii=False, indent=1) + '\n')
            for error in errors:
                print('FAIL', error, flush=True)
        if errors:
            raise SystemExit(1)
        print(f'PASS {len(results)} captures', flush=True)
