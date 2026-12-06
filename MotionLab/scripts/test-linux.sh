#!/usr/bin/env bash
# Runs the MotionLabCore test suite on Linux inside Docker (Swift 6.0 + SQLite headers).
# Only MotionLabCore and its tests build on Linux; the macOS adapters and the SwiftUI app are
# compiled out there (#if os(macOS) / #if canImport(...)). Build the app itself on a Mac.
#
#   scripts/test-linux.sh            # build the image if missing, run `swift test`
#   scripts/test-linux.sh --rebuild  # rebuild the image first
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${IMAGE:-motionlab-swift-test:6.0}"
if [[ "${1:-}" == "--rebuild" ]] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "==> Building $IMAGE"
  docker build -t "$IMAGE" - <<'DOCKERFILE'
FROM swift:6.0-noble
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
DOCKERFILE
fi

echo "==> swift test (Linux)"
docker run --rm -v "$PWD":/src -w /src "$IMAGE" swift test --build-path /src/.build-linux
