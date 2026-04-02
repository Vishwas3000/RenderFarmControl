#!/usr/bin/env python3
"""
Flamenco Worker Bootstrap Server
Serves setup-worker.sh from this directory so workers can bootstrap
without mounting shared storage first.

Run on the Manager machine:
    python3 serve.py

Workers then run:
    curl -s http://192.168.1.87:9000/setup-worker.sh | bash
"""
import http.server
import os
import socket

PORT = 9000
DIR  = os.path.dirname(os.path.abspath(__file__))

def get_lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    finally:
        s.close()

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=DIR, **kwargs)
    def log_message(self, fmt, *args):
        print(f"  [{self.address_string()}] {fmt % args}")

ip = get_lan_ip()
print(f"\n  Flamenco Worker Bootstrap Server")
print(f"  Serving: {DIR}")
print(f"\n  Workers run this ONE command to join the farm:")
print(f"\n    curl -s http://{ip}:{PORT}/setup-worker.sh | bash\n")

http.server.HTTPServer.allow_reuse_address = True
with http.server.HTTPServer(("", PORT), Handler) as httpd:
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n  Stopped.")
