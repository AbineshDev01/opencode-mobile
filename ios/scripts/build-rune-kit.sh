#!/bin/zsh
# One Rust runtime for both Swift products. Source is pinned, staged read-only, and
# built on the iOS worker (never Studio). --update-lock explicitly refreshes Cargo.lock.
set -euo pipefail
ROOT="${0:A:h:h}"
BRIDGE="$ROOT/tools/rune-ios-bridge"
RUNE_DIR="${RUNE_DIR:-$HOME/code/open-source/rune}"
REMOTE="${BUILD_HOST:-mini}"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/rune-kit-stage.XXXXXX")"
REMOTE_DIR=""
cleanup() {
  rm -rf "$STAGE"
  [[ -z "$REMOTE_DIR" ]] || ssh "$REMOTE" "rm -rf '$REMOTE_DIR'"
}
trap cleanup EXIT
cp -R "$BRIDGE/." "$STAGE/"
# Pin the crate archive as well as its lockfile; the patch only adds PNG caching
# and removes unused decoders. resvg still owns all compositing.
curl --fail --silent --show-error --location https://static.crates.io/crates/resvg/resvg-0.50.0.crate -o "$STAGE/resvg.crate"
[[ "$(shasum -a 256 "$STAGE/resvg.crate" | cut -d ' ' -f 1)" == 77bb4b284cf8a5c8ae721594af53387fb755d2196fddb32b2acfb4fa9251fa0c ]]
tar -C "$STAGE" -xf "$STAGE/resvg.crate"
rm "$STAGE/resvg.crate"
patch -d "$STAGE/resvg-0.50.0" -p1 < "$BRIDGE/resvg-png-cache.patch"
mkdir -p "$STAGE/upstream" "$STAGE/rune-mermaid" "$STAGE/rune-ios-ffi/src/svg"
git -C "$RUNE_DIR" archive b4f1410a8 crates/rune-mermaid/src crates/rune-image/src/svg | tar -C "$STAGE/upstream" -xf -
mv "$STAGE/upstream/crates/rune-mermaid/src" "$STAGE/rune-mermaid/src"
cp "$STAGE/rune-mermaid-Cargo.toml" "$STAGE/rune-mermaid/Cargo.toml"
cp "$STAGE/ios_export.rs" "$STAGE/rune-mermaid/src/"
printf '\npub mod ios_export;\n' >> "$STAGE/rune-mermaid/src/lib.rs"
cp "$STAGE/upstream/crates/rune-image/src/svg/"{budget,css}.rs "$STAGE/rune-ios-ffi/src/svg/"
printf '// Bridge regressions live in src/tests.rs.\n' > "$STAGE/rune-ios-ffi/src/svg/budget_tests.rs"
rm -rf "$STAGE/upstream"
REMOTE_DIR="$(ssh "$REMOTE" 'mktemp -d /tmp/rune-kit-build.XXXXXX')"
tar -C "$STAGE" -cf - . | ssh "$REMOTE" "tar -C '$REMOTE_DIR' -xf -"
ssh "$REMOTE" zsh -s -- "$REMOTE_DIR" "${1:-}" <<'BUILD'
set -euo pipefail
cd "$1"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
export RUSTFLAGS="--remap-path-prefix=$HOME=/src --remap-path-prefix=$PWD=/build --remap-path-prefix=/Users=/u --remap-path-prefix=/tmp=/t --remap-path-prefix=/private/tmp=/t"
if [[ "${2:-}" == "--update-lock" ]]; then cargo generate-lockfile; fi
cargo test --locked -p rune-ios-ffi --release
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
  cargo build --locked --release -p rune-ios-ffi --target "$target"
done
libs=(target/aarch64-apple-ios/release/librune_ios_ffi.a target/aarch64-apple-ios-sim/release/librune_ios_ffi.a)
strip -S -x $libs
for lib in $libs; do
  if LC_ALL=C grep -a -E 'UIRemoteKeyboardWindow|allWindowsIncluding|variableBlur|inputNormalizeEdges|(^|[^k])CAFilter|private_api|private-apis-disabled|disable-private-apis|kitlangton|scrawl|Scrawl|voice-logs|workers\.dev|itms-|capture_app_screenshot|/Users/' "$lib" >/dev/null; then
    print -u2 "Forbidden string in $lib"; exit 1
  fi
  print "String audit clean: $lib ($(stat -f %z "$lib") bytes)"
done
xcodebuild -create-xcframework -library "$PWD/$libs[1]" -headers "$PWD/include" -library "$PWD/$libs[2]" -headers "$PWD/include" -output "$PWD/RuneKit.xcframework"
BUILD
if [[ "${1:-}" == "--update-lock" ]]; then
  scp "$REMOTE:$REMOTE_DIR/Cargo.lock" "$BRIDGE/Cargo.lock"
fi
rm -rf "$ROOT/Vendor/RuneKit/RuneKit.xcframework"
ssh "$REMOTE" "tar -C '$REMOTE_DIR' -cf - RuneKit.xcframework" | tar -C "$ROOT/Vendor/RuneKit" -xf -
cp "$BRIDGE/VENDORED_FROM" "$ROOT/Vendor/RuneKit/VENDORED_FROM"
