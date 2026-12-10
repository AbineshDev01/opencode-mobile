#!/bin/zsh
# The tap-target release gate (OC-471): builds the app and runs
# TapTargetAuditTests (every control's centre and corners, and the in-app
# hit sweep) against its own session lab. Inside a simulator lease or a
# worker, which sets SIM_UDID and SIM_DD:
#
#   hivemind run --transparent --worker mini -- scripts/tap-audit.sh
#   mac-sim-lease -- scripts/tap-audit.sh [TestMethod ...]
#
# Exits non-zero on any finding; the failing controls are printed as
# `TAP-AUDIT` lines. The result bundle lands in $LEASE_OUT when set, else
# .lab-output/tap-audit/.
cd "${0:A:h:h}"
GATE_NAME=tap-audit
GATE_OUT=${LEASE_OUT:-$PWD/.lab-output/tap-audit}
GATE_CLASS=TapTargetAuditTests
GATE_FILTER="TAP-AUDIT"
GATE_DEFAULT_TESTS=(OpenCodeUITests/TapTargetAuditTests)
source scripts/lab-gate.sh
