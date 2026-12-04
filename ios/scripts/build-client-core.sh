#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$IOS_DIR/.." && pwd)"
DEFAULT_CLIENT_CORE_DIR="$(cd "$REPO_ROOT/.." && pwd)/client-core-rs"
PINNED_COMMIT="781c143143e43714813e0b729e58c7aac32ffbc4"
CLIENT_CORE_REPO_URL="${CLIENT_CORE_RS_URL:-git@github.com:anomalyco/client-core-rs.git}"

BUILD_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dev)
      BUILD_ARGS+=("--dev")
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--dev]"
      echo "  --dev   Build with the faster mobile-dev profile instead of mobile"
      echo ""
      echo "Environment:"
      echo "  CLIENT_CORE_RS_DIR  Path to anomalyco/client-core-rs checkout"
      echo "                      (default: $DEFAULT_CLIENT_CORE_DIR; cloned at $PINNED_COMMIT if absent)"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

CLIENT_CORE_DIR="${CLIENT_CORE_RS_DIR:-$DEFAULT_CLIENT_CORE_DIR}"

if [[ ! -d "$CLIENT_CORE_DIR" ]]; then
  echo "==> Cloning anomalyco/client-core-rs ($PINNED_COMMIT) into $CLIENT_CORE_DIR"
  git clone --no-checkout "$CLIENT_CORE_REPO_URL" "$CLIENT_CORE_DIR"
  git -C "$CLIENT_CORE_DIR" fetch --depth=1 origin "$PINNED_COMMIT" || true
  git -C "$CLIENT_CORE_DIR" checkout "$PINNED_COMMIT"
fi

BUILD_HELPER="$CLIENT_CORE_DIR/scripts/build-ios-xcframework.sh"
if [[ ! -x "$BUILD_HELPER" ]]; then
  echo "Error: build script not found or not executable at $BUILD_HELPER" >&2
  exit 1
fi

echo "==> Building opencode_core.xcframework from $CLIENT_CORE_DIR"
(cd "$CLIENT_CORE_DIR" && "$BUILD_HELPER" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"})

SRC_XCFRAMEWORK="$CLIENT_CORE_DIR/target/ios/opencode_core.xcframework"
DST_DIR="$IOS_DIR/Vendor/OpenCodeCore"
DST_XCFRAMEWORK="$DST_DIR/opencode_core.xcframework"

if [[ ! -d "$SRC_XCFRAMEWORK" ]]; then
  echo "Error: expected XCFramework not found at $SRC_XCFRAMEWORK" >&2
  exit 1
fi

mkdir -p "$DST_DIR"
rm -rf "$DST_XCFRAMEWORK"
cp -R "$SRC_XCFRAMEWORK" "$DST_XCFRAMEWORK"

echo "==> Copied XCFramework to $DST_XCFRAMEWORK"
