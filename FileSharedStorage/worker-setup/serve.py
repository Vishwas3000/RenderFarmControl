#!/usr/bin/env python3
"""
Flamenco Worker Bootstrap Server
Serves setup-worker.sh from this directory so workers can bootstrap
without mounting shared storage first.

Run on the Manager machine:
    python3 serve.py

Workers then run the printed curl command (includes the secret token).
Token can be set via env var: TOKEN=mysecret python3 serve.py
"""
import http.server
import os
import secrets
import socket
import getpass
import urllib.parse

PORT = 9000
DIR  = os.path.dirname(os.path.abspath(__file__))

def get_lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    finally:
        s.close()

# ── Token setup ───────────────────────────────────────────────────────────────
env_token = os.environ.get("TOKEN", "").strip()
if env_token:
    TOKEN = env_token
    print(f"\n  Using token from $TOKEN env var.")
else:
    print("\n  Set a token/password for this server (leave blank to auto-generate):")
    try:
        entered = getpass.getpass("  Token › ").strip()
    except (EOFError, KeyboardInterrupt):
        entered = ""
    TOKEN = entered if entered else secrets.token_urlsafe(12)
    if not entered:
        print(f"  Auto-generated token: {TOKEN}")

# ── Handler ───────────────────────────────────────────────────────────────────
class TokenHandler(http.server.SimpleHTTPRequestHandler):
    """Require /TOKEN/filename in the URL path."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=DIR, **kwargs)

    def do_GET(self):
        prefix = f"/{ENCODED_TOKEN}/"
        if not self.path.startswith(prefix):
            self.send_error(403, "Forbidden - invalid or missing token")
            return
        # Strip the token prefix so SimpleHTTPRequestHandler sees /filename
        self.path = self.path[len(prefix) - 1:]  # keep leading /
        super().do_GET()

    def log_message(self, fmt, *args):
        print(f"  [{self.address_string()}] {fmt % args}")

# ── Start ─────────────────────────────────────────────────────────────────────
ip = get_lan_ip()
print(f"\n  Flamenco Worker Bootstrap Server")
print(f"  Serving: {DIR}")
ENCODED_TOKEN = urllib.parse.quote(TOKEN, safe='')
print(f"\n  Workers run this ONE command to join the farm:")
print(f"\n    curl -s http://{ip}:{PORT}/{ENCODED_TOKEN}/setup-worker.sh -o /tmp/setup-worker.sh && bash /tmp/setup-worker.sh\n")

http.server.HTTPServer.allow_reuse_address = True
with http.server.HTTPServer(("", PORT), TokenHandler) as httpd:
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n  Stopped.")
