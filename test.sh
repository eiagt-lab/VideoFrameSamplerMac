#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd -P)"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/VideoFrameSampler-tests.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT

swiftc -O -parse-as-library \
  "$ROOT/Sources/VideoFrameSampler/SubjectExposureCurve.swift" \
  "$ROOT/Sources/VideoFrameSampler/SolidSubjectOverlay.swift" \
  "$ROOT/Sources/VideoFrameSampler/MotionCompositor.swift" \
  "$ROOT/Tests/MotionCompositorTests.swift" \
  -o "$TEST_DIR/MotionCompositorTests" \
  -framework CoreGraphics

"$TEST_DIR/MotionCompositorTests"

swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  "$ROOT/Sources/VideoFrameSampler/SolidSubjectOverlay.swift" \
  "$ROOT/Sources/VideoFrameSampler/SubjectExposureCurve.swift" \
  "$ROOT/Sources/VideoFrameSampler/MotionCompositor.swift" \
  "$ROOT/Sources/VideoFrameSampler/SamplerViewModel.swift" \
  "$ROOT/Sources/VideoFrameSampler/SolidClipPreset.swift" \
  "$ROOT/Sources/VideoFrameSampler/CompositeExporter.swift" \
  "$ROOT/Tests/FrameSelectionTests.swift" \
  -o "$TEST_DIR/FrameSelectionTests"

"$TEST_DIR/FrameSelectionTests" "$ROOT/Tests/Fixtures/frame-selection.mov" "$TEST_DIR" \
  "$ROOT/Tests/Fixtures/subject-exposure.mov" "$ROOT/Tests/Fixtures/full-resolution.mov"

swift build --package-path "$ROOT" -c release --force-resolved-versions --product video-frame-sampler-mcp
MCP_BIN_DIR="$(swift build --package-path "$ROOT" -c release --show-bin-path)"
python3 "$ROOT/Tests/mcp_smoke.py" "$MCP_BIN_DIR/video-frame-sampler-mcp"
