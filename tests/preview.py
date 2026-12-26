#!/usr/bin/env python3
"""Serve only the view sources and synthetic fixtures, on loopback."""
import argparse
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

parser = argparse.ArgumentParser()
parser.add_argument("--bootstrap", type=Path, help="directory containing Bootstrap cascade.css and mobile.css")
parser.add_argument("--port", type=int, default=18642)
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
modules = root / "packages/luci-app-onboarding/htdocs/luci-static/resources"
files = {
    "/": root / "tests/preview.html",
    "/overview.js": root / "luci/overview.js",
    "/novax.js": modules / "novax.js",
    "/novax.css": modules / "novax.css",
    "/setup.js": modules / "view/onboarding/index.js",
    "/fan.js": root / "packages/luci-app-novax-fanctrl/htdocs/luci-static/resources/view/novax_fanctrl/index.js",
    "/dns.js": root / "packages/luci-app-v6dns-policy/htdocs/luci-static/resources/view/v6dns_policy/status.js",
}
if args.bootstrap:
    for name in ["cascade.css", "mobile.css"]:
        files["/" + name] = args.bootstrap / name


class Preview(BaseHTTPRequestHandler):
    def do_GET(self):
        path = urlsplit(self.path).path
        if not args.bootstrap and path in ["/cascade.css", "/mobile.css"]:
            self.send_response(204)
            self.end_headers()
            return
        f = files.get(path)
        if not f:
            self.send_error(404)
            return
        content = f.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", {"css": "text/css", "js": "text/javascript", "html": "text/html"}[f.suffix[1:]] + ";charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(content)

    def log_message(self, fmt, *values):
        pass


ThreadingHTTPServer(("127.0.0.1", args.port), Preview).serve_forever()
