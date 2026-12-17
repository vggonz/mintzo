#!/usr/bin/env bash
# Runs the MintzaCore tests on Linux (Docker). Does not consume GitHub Actions minutes.
# Usage: scripts/test-core.sh [extra arguments for swift test]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="mintza-swift-test:6.1"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  docker build -t "$IMAGE" -f "$ROOT/scripts/docker/Dockerfile.swift-test" "$ROOT/scripts/docker"
fi

docker run --rm \
  -v "$ROOT/Packages/MintzaCore":/src \
  -v mintza-core-build:/src/.build \
  -w /src \
  "$IMAGE" \
  bash -c 'swift test "$@"; rc=$?; chown -R '"$(id -u):$(id -g)"' /src/Package.resolved 2>/dev/null; exit $rc' _ "$@"
