#!/usr/bin/env python3
"""Bundle the checked-in review, screenshots and measurements without a server."""
import argparse
import base64
import json
from pathlib import Path

source = Path(__file__).resolve().parents[2] / 'evidence/vantage'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('out', type=Path, help='new HTML file to write')
args = parser.parse_args()
html = (source / 'index.html').read_text(encoding='utf-8')
assert html.count('const packed = null;') == 1
assets = ['computed.json', '../devices-list-desktop.png', '../devices-width-desktop.png']
assets.extend(sorted(item.name for item in source.glob('*.png') if not item.name.startswith('compare-')))
data = {name:base64.b64encode((source/name).read_bytes()).decode('ascii') for name in assets}
html = html.replace('const packed = null;', 'const packed = ' + json.dumps(data) + ';')
html = html.replace("img-src 'self' file:", "img-src blob:")
args.out.parent.mkdir(parents=True, exist_ok=True)
with args.out.open('x', encoding='utf-8') as stream:
    stream.write(html)
print(f'Packed {len(assets) - 1} image files and computed styles')
