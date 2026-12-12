"""Export only exception types and symbol names from the disposable Trio simulator."""
import json
import os
from pathlib import Path

reports = Path.home() / "Library/Logs/DiagnosticReports"
sim = Path.home() / "Library/Developer/CoreSimulator/Devices" / os.environ["SIM"] / "data/Library/Logs/CrashReporter"
for directory in [reports, sim]:
    for path in sorted(directory.glob("Trio*.ips")):
        try:
            raw = path.read_text()
            first, i = json.JSONDecoder().raw_decode(raw)
            record = json.loads(raw[i:]) if raw[i:].strip() else first
            print(record.get("procName"), record.get("pid"), record.get("exception", {}).get("type"), record.get("exception", {}).get("signal"))
            for n, thread in enumerate(record.get("threads", [])):
                if n == 0 or thread.get("triggered"):
                    for frame in thread.get("frames", [])[:50]:
                        print(n, frame.get("symbol", "unknown"), frame.get("symbolLocation"))
        except (OSError, ValueError, AttributeError):
            print("Diagnostic unavailable")

# If XCTest cannot read the app, distinguish a blocked UI thread from termination.
import subprocess
ps = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True)
for line in ps.splitlines():
    if line.rstrip().endswith("/Trio.app/Trio"):
        pid = line.split()[0]
        print("Running simulator process", pid)
        sample = Path(os.environ["RUNNER_TEMP"]) / "simulator-sample.txt"
        subprocess.run(["sample", pid, "1", "-file", str(sample)], timeout=12, check=False)
        if sample.exists():
            graph = sample.read_text(errors="replace").partition("Call graph:")[2]
            for frame in graph.splitlines()[:95]:
                if "(in " in frame:
                    print(frame.partition("  [0x")[0][:325])
