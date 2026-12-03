#!/usr/bin/env python3
"""impl: PLAY-THUMB-001…005 — run the production thumbnail-plan tests without full Xcode."""
from pathlib import Path
import subprocess
import tempfile

# impl: PLAY-THUMB-001 — the SPEC/README.md command's compile and run entry point.
ROOT = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="play-seek-thumbnail-") as stage:
    executable = str(Path(stage) / "seek-thumbnail-tests")
    sources = [
        "Sources/Play/Overlay/ThumbnailPlan.swift",
        "Tests/PlayUnitTests/ThumbnailPlanTests.swift",
        "Tests/SeekThumbnailHarness/main.swift",
    ]
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors",
                    "-module-cache-path", str(ROOT / "build" / "seek-thumbnail-module-cache"),
                    "-D", "THUMBNAIL_HARNESS",
                    *sources, "-o", executable], cwd=ROOT, timeout=60, check=True)
    result = subprocess.run([executable], timeout=10)
    raise SystemExit(result.returncode)
