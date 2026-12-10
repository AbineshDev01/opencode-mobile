# App devbox: retired

The shared Mac mini devbox at `ios-devbox` retired 2026-11-29. iOS work now runs on
`mini`: through HiveMind (`hivemind run --worker mini -- <cmd>`, or
`hivemind run --transparent -- scripts/test-tier.sh …`) or on a leased local
simulator (`~/bin/mac-sim-lease -- <cmd>`). Never use the Pro for builds or tests.

`scripts/lane` and `scripts/devbox/lane` remain in the tree for the old lane
workflow, but their default host no longer exists. `scripts/devbox-test.sh` and
`scripts/devbox/install.sh` are deleted; use the test tiers above instead.
