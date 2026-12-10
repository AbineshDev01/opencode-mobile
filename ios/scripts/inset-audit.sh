#!/bin/zsh
# The optical-inset release gate (OC-477): builds the app and runs
# OpticalInsetLabTests against its own session lab. Inside a simulator lease
# or a worker, which sets SIM_UDID and SIM_DD:
#
#   hivemind run --transparent --worker mini -- scripts/inset-audit.sh
#   mac-sim-lease -- scripts/inset-audit.sh [TestMethod ...]
#   mac-sim-lease -- scripts/inset-audit.sh testSurveyAppGlyphInsets   # the whole app, not asserted
#
# Exits non-zero on any finding; each is printed as an `OPTICAL FAIL` line.
# Annotated crops and insets.tsv land in $LEASE_OUT/optical-insets when set,
# else .lab-output/optical-insets/; the result bundle beside them.
cd "${0:A:h:h}"
GATE_NAME=inset-audit
GATE_OUT=${LEASE_OUT:-$PWD/.lab-output}/optical-insets
export TEST_RUNNER_OPTICAL_INSETS_OUT=$GATE_OUT
GATE_CLASS=OpticalInsetLabTests
GATE_FILTER="OPTICAL"
GATE_SUMMARY="crops and insets.tsv in $GATE_OUT"
GATE_DEFAULT_TESTS=(
  OpenCodeUITests/OpticalInsetLabTests/testComposerAndCapsuleGlyphsSitEquallyInsetAtRest
  OpenCodeUITests/OpticalInsetLabTests/testPillGlyphsSitEquallyInsetAtRest
  OpenCodeUITests/OpticalInsetLabTests/testCallStatusPillGlyphSitsInItsEndCap
)
source scripts/lab-gate.sh
