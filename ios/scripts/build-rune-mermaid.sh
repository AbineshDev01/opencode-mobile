#!/bin/zsh
# Reproducibly builds Vendor/RuneMermaidKit/RuneMermaid.xcframework from Rune's
# read-only `crates/rune-mermaid/src` and `tools/rune-mermaid-bridge`.
#
# Never modifies the Rune repository. Never runs cargo/xcodebuild on Studio:
# when run on Studio (or when BUILD_HOST is set), stages to `mini` via ssh/scp,
# compiles both iOS slices (`aarch64-apple-ios` + `aarch64-apple-ios-sim`),
# runs Rust unit tests, packages the XCFramework, audits for forbidden App Store
# strings, and copies the finished XCFramework back.
#
# Usage:
#   scripts/build-rune-mermaid.sh
#   RUNE_DIR=/path/to/rune scripts/build-rune-mermaid.sh
set -euo pipefail

ROOT="${0:A:h:h}"
BRIDGE_DIR="$ROOT/tools/rune-mermaid-bridge"
RUNE_DIR="${RUNE_DIR:-$HOME/code/open-source/rune}"
RUNE_MERMAID_SRC="$RUNE_DIR/crates/rune-mermaid/src"
OUT_XCF="$ROOT/Vendor/RuneMermaidKit/RuneMermaid.xcframework"
LOCAL_HOST="$(hostname -s 2>/dev/null || hostname)"

if [[ ! -d "$RUNE_MERMAID_SRC" ]]; then
  print -u2 "build-rune-mermaid: missing read-only rune-mermaid source at $RUNE_MERMAID_SRC"
  exit 1
fi
if [[ ! -d "$BRIDGE_DIR" ]]; then
  print -u2 "build-rune-mermaid: missing bridge directory at $BRIDGE_DIR"
  exit 1
fi

run_local_build() {
  local build_dir="$1"
  local out_xcf="$2"

  export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

  # Verify required Rust iOS targets are installed.
  local installed
  installed="$(rustup target list --installed)"
  for tgt in aarch64-apple-ios aarch64-apple-ios-sim; do
    if ! print -r -- "$installed" | grep -qx "$tgt"; then
      print -u2 "build-rune-mermaid: missing rustup target $tgt (run: rustup target add $tgt)"
      exit 1
    fi
  done

  # Append `pub mod ios_export;` ONLY inside the temporary staged copy of lib.rs.
  if ! grep -q '^pub mod ios_export;$' "$build_dir/rune-mermaid/src/lib.rs"; then
    printf '\npub mod ios_export;\n' >> "$build_dir/rune-mermaid/src/lib.rs"
  fi

  local remap_flags="--remap-path-prefix=$HOME=/src --remap-path-prefix=$build_dir=/build --remap-path-prefix=/Users=/u --remap-path-prefix=/tmp=/t --remap-path-prefix=/private/tmp=/t"

  print "build-rune-mermaid: running Rust unit tests..."
  (cd "$build_dir" && RUSTFLAGS="$remap_flags" cargo test -p rune-mermaid-ffi -- --nocapture)

  print "build-rune-mermaid: compiling aarch64-apple-ios (release)..."
  (cd "$build_dir" && RUSTFLAGS="$remap_flags" cargo build --release -p rune-mermaid-ffi --target aarch64-apple-ios)

  print "build-rune-mermaid: compiling aarch64-apple-ios-sim (release)..."
  (cd "$build_dir" && RUSTFLAGS="$remap_flags" cargo build --release -p rune-mermaid-ffi --target aarch64-apple-ios-sim)

  local dev_lib="$build_dir/target/aarch64-apple-ios/release/librune_mermaid_ffi.a"
  local sim_lib="$build_dir/target/aarch64-apple-ios-sim/release/librune_mermaid_ffi.a"
  strip -S -x "$dev_lib" "$sim_lib"

  # App Store string hygiene audit on BOTH slices before packaging.
  local forbidden=(
    UIRemoteKeyboardWindow allWindowsIncluding variableBlur inputNormalizeEdges '(^|[^k])CAFilter'
    private_api private-apis-disabled disable-private-apis
    kitlangton scrawl Scrawl voice-logs 'workers\.dev' itms- capture_app_screenshot
    '/Users/kit' '/Users/administrator'
  )
  local failed=0
  for lib in "$dev_lib" "$sim_lib"; do
    local hits=()
    for pat in "${forbidden[@]}"; do
      local n
      n=$( (LC_ALL=C grep -a -o -E -- "$pat" "$lib" || true) | wc -l | tr -d ' ' )
      (( n > 0 )) && hits+=("${pat}x${n}")
    done
    local kb=$(( $(stat -f %z "$lib") / 1024 ))
    if (( ${#hits} )); then
      failed=1
      print -u2 "FAIL ${lib:t} (${kb} KB): ${hits[*]}"
    else
      print "ok   ${lib:t} (${kb} KB) — clean of ${#forbidden} forbidden patterns"
    fi
  done
  if (( failed )); then
    print -u2 "build-rune-mermaid: forbidden strings detected in static library!"
    exit 1
  fi

  rm -rf "$out_xcf"
  mkdir -p "${out_xcf:h}"
  xcodebuild -create-xcframework \
    -library "$dev_lib" -headers "$build_dir/include" \
    -library "$sim_lib" -headers "$build_dir/include" \
    -output "$out_xcf" >/dev/null

  print "build-rune-mermaid: packaged $out_xcf"
}

stage_tree() {
  local stage="$1"
  rm -rf "$stage"
  mkdir -p "$stage/rune-mermaid/src"
  cp "$BRIDGE_DIR/Cargo.toml" "$stage/Cargo.toml"
  cp -R "$BRIDGE_DIR/rune-shim" "$stage/rune-shim"
  cp -R "$BRIDGE_DIR/rune-mermaid-ffi" "$stage/rune-mermaid-ffi"
  cp -R "$BRIDGE_DIR/include" "$stage/include"
  cp "$BRIDGE_DIR/rune-mermaid-Cargo.toml" "$stage/rune-mermaid/Cargo.toml"
  cp -R "$RUNE_MERMAID_SRC/." "$stage/rune-mermaid/src/"
  cp "$BRIDGE_DIR/ios_export.rs" "$stage/rune-mermaid/src/ios_export.rs"
}

# Respect Studio's zero-build rule by delegating to `mini` unless explicitly local.
if [[ "${BUILD_LOCAL:-0}" != "1" && ( "${LOCAL_HOST:l}" == *studio* || -n "${BUILD_HOST:-}" ) ]]; then
  REMOTE="${BUILD_HOST:-mini}"
  TMP_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/rune-mermaid-stage.XXXXXX")"
  trap 'rm -rf "$TMP_STAGE"' EXIT
  stage_tree "$TMP_STAGE"

  REMOTE_DIR="/tmp/rune-mermaid-ios-build"
  print "build-rune-mermaid: staging to $REMOTE:$REMOTE_DIR..."
  ssh "$REMOTE" "rm -rf '$REMOTE_DIR' && mkdir -p '$REMOTE_DIR'"
  tar -C "$TMP_STAGE" -cf - . | ssh "$REMOTE" "tar -C '$REMOTE_DIR' -xf -"

  ssh "$REMOTE" "zsh -s" -- "$REMOTE_DIR" <<'REMOTE_EOF'
set -euo pipefail
BUILD_DIR="$1"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

if ! grep -q '^pub mod ios_export;$' "$BUILD_DIR/rune-mermaid/src/lib.rs"; then
  printf '\npub mod ios_export;\n' >> "$BUILD_DIR/rune-mermaid/src/lib.rs"
fi

REMAP="--remap-path-prefix=$HOME=/src --remap-path-prefix=$BUILD_DIR=/build --remap-path-prefix=/Users=/u --remap-path-prefix=/tmp=/t --remap-path-prefix=/private/tmp=/t"

print "build-rune-mermaid (remote): running Rust unit tests..."
(cd "$BUILD_DIR" && RUSTFLAGS="$REMAP" cargo test -p rune-mermaid-ffi -- --nocapture)

print "build-rune-mermaid (remote): compiling aarch64-apple-ios (release)..."
(cd "$BUILD_DIR" && RUSTFLAGS="$REMAP" cargo build --release -p rune-mermaid-ffi --target aarch64-apple-ios)

print "build-rune-mermaid (remote): compiling aarch64-apple-ios-sim (release)..."
(cd "$BUILD_DIR" && RUSTFLAGS="$REMAP" cargo build --release -p rune-mermaid-ffi --target aarch64-apple-ios-sim)

DEV_LIB="$BUILD_DIR/target/aarch64-apple-ios/release/librune_mermaid_ffi.a"
SIM_LIB="$BUILD_DIR/target/aarch64-apple-ios-sim/release/librune_mermaid_ffi.a"
strip -S -x "$DEV_LIB" "$SIM_LIB"

FORBIDDEN=(
  UIRemoteKeyboardWindow allWindowsIncluding variableBlur inputNormalizeEdges '(^|[^k])CAFilter'
  private_api private-apis-disabled disable-private-apis
  kitlangton scrawl Scrawl voice-logs 'workers\.dev' itms- capture_app_screenshot
  '/Users/kit' '/Users/administrator'
)
FAILED=0
for LIB in "$DEV_LIB" "$SIM_LIB"; do
  HITS=()
  for PAT in "${FORBIDDEN[@]}"; do
    N=$( (LC_ALL=C grep -a -o -E -- "$PAT" "$LIB" || true) | wc -l | tr -d ' ' )
    (( N > 0 )) && HITS+=("${PAT}x${N}")
  done
  KB=$(( $(stat -f %z "$LIB") / 1024 ))
  if (( ${#HITS} )); then
    FAILED=1
    print -u2 "FAIL ${LIB:t} (${KB} KB): ${HITS[*]}"
  else
    print "ok   ${LIB:t} (${KB} KB) — clean of ${#FORBIDDEN} forbidden patterns"
  fi
done
if (( FAILED )); then
  print -u2 "build-rune-mermaid: forbidden strings detected in static library!"
  exit 1
fi

OUT_REMOTE="$BUILD_DIR/RuneMermaid.xcframework"
rm -rf "$OUT_REMOTE"
xcodebuild -create-xcframework \
  -library "$DEV_LIB" -headers "$BUILD_DIR/include" \
  -library "$SIM_LIB" -headers "$BUILD_DIR/include" \
  -output "$OUT_REMOTE" >/dev/null
print "build-rune-mermaid (remote): packaged $OUT_REMOTE"
REMOTE_EOF

  rm -rf "$OUT_XCF"
  mkdir -p "${OUT_XCF:h}"
  ssh "$REMOTE" "tar -C '$REMOTE_DIR' -cf - RuneMermaid.xcframework" | tar -C "${OUT_XCF:h}" -xf -
  ssh "$REMOTE" "rm -rf '$REMOTE_DIR'"
  print "build-rune-mermaid: installed $OUT_XCF"
  du -sh "$OUT_XCF" "$OUT_XCF"/ios-arm64/*.a "$OUT_XCF"/ios-arm64-simulator/*.a
else
  TMP_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/rune-mermaid-build.XXXXXX")"
  trap 'rm -rf "$TMP_STAGE"' EXIT
  stage_tree "$TMP_STAGE"
  run_local_build "$TMP_STAGE" "$OUT_XCF"
  du -sh "$OUT_XCF" "$OUT_XCF"/ios-arm64/*.a "$OUT_XCF"/ios-arm64-simulator/*.a
fi