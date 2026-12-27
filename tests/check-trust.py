#!/usr/bin/env python3
"""Verify the trust store produced by the pinned ca-certificates package."""

import hashlib
import re
import ssl
import sys
from pathlib import Path

store = Path(sys.argv[1]) / "etc/ssl"
assert (store / "cert.pem").readlink() == Path("/etc/ssl/certs/ca-certificates.crt")
certs = store / "certs"
bundle = certs / "ca-certificates.crt"
files = [p for p in certs.glob("*.crt") if p != bundle]
assert all(p.is_file() and not p.is_symlink() for p in files)
links = [p for p in certs.iterdir() if re.fullmatch(r"[0-9a-f]{8}\.\d+", p.name)]
assert sorted(p.readlink() for p in links) == sorted(Path(p.name) for p in files)

# ca-certificates 20260816-r2 from the locked tree, including its exclusions.
digest = "64e7c24b0536b525fb19b145768bd5e6e12ced0df3db837c34553ea789acd143"
assert hashlib.sha256(bundle.read_bytes()).hexdigest() == digest
pems = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", bundle.read_text(), re.DOTALL)
roots = {ssl.PEM_cert_to_DER_cert(pem) for pem in pems}
assert len(roots) == len(pems) == len(files) == 120
assert roots == {ssl.PEM_cert_to_DER_cert(p.read_text()) for p in files}
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.load_verify_locations(cafile=str(bundle))
assert ctx.cert_store_stats()["x509"] == len(roots)
print(f"PASS {len(roots)} unique trust anchors, bundle and hash links")
