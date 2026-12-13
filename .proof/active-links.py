"""Deliver a fixed synthetic link to the foreground simulator when XCTest reaches each step."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import os
import subprocess

LINKS = {
    "/fruit": "0b94d846-9340-448a-918c-a9656e138c39",
    "/cereal": "a8cc404d-830d-474c-92ec-febfc37569d5",
    "/invalid": "a8cc404d-830d-474c-92ec-febfc37569d5?save=true",
}

class LinkHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in LINKS:
            self.send_error(404)
            return
        url = "trio://meal-draft/" + LINKS[self.path]
        result = subprocess.run(["xcrun", "simctl", "openurl", os.environ["SIM"], url], timeout=60)
        self.send_response(200 if result.returncode == 0 else 500)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"opened" if result.returncode == 0 else b"failed")

HTTPServer(("127.0.0.1", 37418), LinkHandler).serve_forever()
