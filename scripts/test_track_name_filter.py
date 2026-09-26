#!/usr/bin/env python3
"""impl: PREF-FILTER-001 — run the production matcher test without full Xcode."""
from pathlib import Path
import subprocess
import tempfile

# impl: PREF-FILTER-001 — the SPEC/README.md command's compile and run entry point.
ROOT = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="play-track-filter-") as stage:
    executable = str(Path(stage) / "track-name-filter-tests")
    sources = [
        "Sources/Play/VLCEngine/TrackCatalog.swift",
        "Sources/Play/Preferences/TrackPreferences.swift",
        "Tests/PlayUnitTests/TrackNameFilterTests.swift",
        "Tests/TrackNameFilterHarness/main.swift",
    ]
    subprocess.run(["swiftc", "-swift-version", "6", "-module-cache-path", str(ROOT / "build" / "track-name-filter-module-cache"),
                    "-D", "TRACK_FILTER_HARNESS",
                    *sources, "-o", executable], cwd=ROOT, timeout=60, check=True)
    result = subprocess.run([executable], timeout=10)
    raise SystemExit(result.returncode)
