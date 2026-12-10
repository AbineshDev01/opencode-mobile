#!/bin/zsh
# Shared simulator lab-gate runner sourced by scripts/tap-audit.sh and
# scripts/inset-audit.sh. Expects GATE_NAME, GATE_OUT, GATE_CLASS, GATE_FILTER,
# and GATE_DEFAULT_TESTS (plus optional GATE_SUMMARY).
set -uo pipefail
scripts/ensure-project.sh >/dev/null || exit $?
: "${SIM_UDID:?run inside mac-sim-lease or hivemind run}"
: "${SIM_DD:?run inside mac-sim-lease or hivemind run}"
mkdir -p "$GATE_OUT"

port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 scripts/session-lab.py --port $port serve > "$GATE_OUT/session-lab.log" 2>&1 &
lab=$!
trap 'kill $lab 2>/dev/null' EXIT
for _ in {1..80}; do
  [[ $(curl -s -o /dev/null -m 1 -w '%{http_code}' http://127.0.0.1:$port/lab/state) == 200 ]] && break
  sleep 0.1
done
export TEST_RUNNER_SESSION_LAB_PORT=$port

only=()
if (( $# )); then
  for t in "$@"; do only+=(-only-testing:OpenCodeUITests/$GATE_CLASS/$t); done
else
  for t in "${GATE_DEFAULT_TESTS[@]}"; do only+=(-only-testing:$t); done
fi
xcb=(-project OpenCode.xcodeproj -scheme OpenCodeApprovals -destination "id=$SIM_UDID" -derivedDataPath "$SIM_DD")
started=$SECONDS
xcodebuild build-for-testing "${xcb[@]}" -quiet || exit 65
bundle="$GATE_OUT/$GATE_NAME-$$.xcresult"
xcodebuild test-without-building "${xcb[@]}" -parallel-testing-enabled NO -resultBundlePath "$bundle" $only 2>&1 \
  | grep --line-buffered -E "$GATE_FILTER|Test Case .*(passed|failed|skipped)|error:|Executed|\*\* TEST"
rc=${pipestatus[1]}
summary=${GATE_SUMMARY:-result bundle $bundle}
print "$GATE_NAME: finished in $(( SECONDS - started )) s, exit $rc ($summary)"
exit $rc
