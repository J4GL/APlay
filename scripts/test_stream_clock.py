#!/usr/bin/env python3
"""impl: PLAY-CLOCK-001…003 — run the production stream-clock tests without full Xcode."""
from pathlib import Path
import subprocess
import tempfile

# impl: PLAY-CLOCK-001 — the SPEC/README.md command's compile and run entry point.
ROOT = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="play-stream-clock-") as stage:
    executable = str(Path(stage) / "stream-clock-tests")
    sources = [
        "Sources/Play/VLCEngine/StreamClockLead.swift",
        "Tests/PlayUnitTests/StreamClockLeadTests.swift",
        "Tests/StreamClockHarness/main.swift",
    ]
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors",
                    "-module-cache-path", str(ROOT / "build" / "stream-clock-module-cache"),
                    "-D", "STREAM_CLOCK_HARNESS",
                    *sources, "-o", executable], cwd=ROOT, timeout=60, check=True)
    result = subprocess.run([executable], timeout=10)
    raise SystemExit(result.returncode)
