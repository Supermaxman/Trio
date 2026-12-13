"""Launch a fixed test scenario or deliver a synthetic link on the disposable simulator."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import os
import subprocess

LINKS = {
    "/fruit": "0b94d846-9340-448a-918c-a9656e138c39",
    "/cereal": "a8cc404d-830d-474c-92ec-febfc37569d5",
    "/invalid": "a8cc404d-830d-474c-92ec-febfc37569d5?save=true",
}

SCENARIOS = {
    "/launch-offline": ["-SyntheticDraftOffline"],
    "/launch-denied": ["-SyntheticDraftDenied"],
    "/launch-disconnected": ["-SyntheticDisconnected"],
    "/launch-online": [],
}

class LinkHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in LINKS:
            url = "trio://meal-draft/" + LINKS[self.path]
            args = ["openurl", os.environ["SIM"], url]
        elif self.path in SCENARIOS:
            args = ["launch", os.environ["SIM"], "org.example.mealdraftstrio",
                    "-SyntheticDraftWalkthrough", *SCENARIOS[self.path]]
        else:
            self.send_error(404)
            return
        result = subprocess.run(["xcrun", "simctl", *args], timeout=90)
        self.send_response(200 if result.returncode == 0 else 500)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"opened" if result.returncode == 0 else b"failed")

HTTPServer(("127.0.0.1", 37418), LinkHandler).serve_forever()
