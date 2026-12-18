#!/usr/bin/env bash
# Runs the MintzoTLS tests on Linux (Docker) against the system OpenSSL: real handshakes with `openssl s_server`.
# Does not consume GitHub Actions minutes.
# Usage: scripts/test-tls.sh [extra arguments for swift test]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="mintzo-swift-test:6.1"

# Rebuild the image when it predates the OpenSSL headers.
if ! docker image inspect "$IMAGE" >/dev/null 2>&1 \
  || ! docker run --rm "$IMAGE" test -f /usr/include/openssl/ssl.h; then
  docker build -t "$IMAGE" -f "$ROOT/scripts/docker/Dockerfile.swift-test" "$ROOT/scripts/docker"
fi

docker run --rm \
  -v "$ROOT/Packages/MintzoTLS":/src \
  -v mintzo-tls-build:/src/.build \
  -w /src \
  "$IMAGE" \
  bash -c 'swift test "$@"; rc=$?; chown -R '"$(id -u):$(id -g)"' /src/Package.resolved 2>/dev/null; exit $rc' _ "$@"
