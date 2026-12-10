# Transcript touch audit

Every build carries a last-resort net (`OpenCode/Core/TouchRecovery.swift`) for anything
that can sit over or disable the transcript. This note is the live contract; the incident
investigations that led to it are in git history.

### November 5 safety net (`TouchRecovery`)

Every build now runs a last-resort net (`OpenCode/Core/TouchRecovery.swift`).
Each owner of something that can sit over or disable the transcript keeps one
watch that inspects only what it controls; a fault held for more than one second
of animation time (`AnimationTimeScale`, so lab slow motion stretches it, but
never past four real seconds) is released by that owner and logged as
`transcript_touch_recovered owner=… reason=… holder=<type> held=<real s> streak=<n> trigger=grace|dead_drag`,
with no text. A fault can carry a hard real-time deadline instead
(`Fault.Grace.wall`), timed from its holder's own start when it knows one
(`Fault.startedAt`). A fault that comes straight back is released again only
after a per-owner back-off (2 s, doubling to a minute; five quiet minutes forgive
it), measured in real time, and logs once per streak. The drawer and Catch Up release touches without
giving the keyboard back, and a recovered SwiftUI sheet clears its own binding,
so it opens again.

| Owner | Faults it releases | Never releases |
| --- | --- | --- |
| `transcript` | list interaction, scroll or pan off on the settled top page; a loading hand-off still unfinished `handoffDeadline` (longest hold + fade + 1 s, 2.5 s) real seconds after it began (`TranscriptMarkHandoff.startedAt`), cancelled; a disabled view between the list and its settled page; a recognizer on the list or a view between it and its page left in began/changed with no touches (`stranded`, toggled off and on) | a hand-off inside its deadline; the page and anything above it (drawer, Catch Up); hover and trackpad-scroll recognizers |
| `drawer` | page touches suspended, the dimming view taking touches, or a card still marked moving, at the closed pose; a card at rest, with no spring or morph, drawn ajar while shut or drawn shut while open (released shut, telling Home); the drawer's pan left in began/changed with no touches (`stranded`, toggled off and on: scroll views wait for it to fail) | an open, dragged or moving drawer |
| `catch_up` | a mode transition, disabled card or shown chrome left behind after Catch Up closed | an open Catch Up |
| `call_orb` | a touch area left on the orb window after the call ended or its anchor detached | a live call's orb or sheet |
| `sheet` | a presentation nobody can see (no window or zero opacity) | media (own watch), alerts, interactive dismissals, nested sheets |
| `zoom` | a leaving viewer still presented after its backdrop faded out | a visible viewer or flight |
| `browser` | a pop whose page already left (off the edge or faded) but never landed; the card's back pan left in began/changed with no touches (`stranded`, toggled off and on: scroll views wait for it to fail) | a page at rest or still on screen |
| `keyboard_composer` | the keyboard-hosted composer host when closed, folding, detached, or left on an old keyboard window | the open sheet on the current keys |
| `plus_menu` | the Plus menu window when closed, handed off, detached, migrated or invisible | an open menu |

Grace resets when the fault clears, changes reason or holder, or the scene
activates or deactivates. Sampling is a 250 ms main-run-loop timer
(`TouchRecoveryClient`, inert in tests, which call `sample(now:wall:)` and
`expedite` directly) that runs only in armed windows (November 7): anything
that arms it keeps it sampling for `TouchRecoverySampler.window` (`wallGrace`
+ 1 s, 5 s) of real time, and it stops once that has passed with no watch
holding a fault or backing off, so a screen at rest wakes the main thread 0
times a second instead of 4. It's armed by every touch (a passive
`TouchRecoveryArmRecognizer` on each window, in every build, when a finger
comes down; it fails at once, so it never sits in a gesture's arbitration), a
new watch, a window appearing or
hiding (Plus menu, call orb, keyboard), the keyboard showing or hiding, the
scene activating, and a transcript appearing, disappearing or changing
session (`TouchProbe.transcriptPageChanged`). A touch on an idle sampler
samples at once, before the dead-drag clock starts, so a fault stranded while
nothing sampled still counts as standing before the finger and a dead drag
expedites it. A fault born outside any window (a sheet presented by a server
event, a hand-off that starts long after its switch) is released one grace
after the next touch, or at once by a dead drag; a hand-off's hard deadline
still runs from its own start. `TouchRecoveryTests` drives the sampler's
clock and timer by hand to pin the quiet-window stop.

### November 6 dead drags (p282)

`TranscriptTouchSafety+DeadDrag.swift` follows every touch that begins in the
settled top transcript's viewport (Touch Probe's window recognizer stays
possible for it and forwards moves and the end). A **dead drag** is one finger,
at least 40 pt vertical and more than 1.5× its horizontal travel, not cancelled,
where the list's pan never began, its offset moved under 1 pt (the list always
bounces, so a working pan moves it), and no other recognizer on the touch
recognized. A reply selection, a text selection in the hit chain, or a visible
control hit outside the list exempts it. It logs
`transcript_touch_dead_drag part=N id=… kind=handoff|disabled|covered|recognizer holder=<type> pan=on|off travel=… recognizers=[Type:furthest state] hit=<chain> list=<chain>`
(burst of three, then one every five seconds), then `expedite`s every watch: a
fault already standing when the finger came down is released at once, outside
its back-off, except one inside a hard deadline. A UIKit leaf that caught two
dead drags in a row is told to stop taking touches only if it is in the list's
window, outside the list's ancestry, not a control, scroll view, window,
controller root or SwiftUI view, and draws nothing (drawn opacity ≤ 0.01, or a
plain `CALayer` with no contents, sublayers, background, border or shadow: shape,
gradient, Metal and player layers draw without contents); it logs
`transcript_touch_recovered owner=transcript reason=invisible … trigger=dead_drag`.
A released catcher takes touches again when any transcript appears, disappears or
changes session, or its own transcript is gone or shows another session
(`transcript_touch_catchers_restored reason=… count=…`).
SwiftUI catchers and other windows' views are only logged. The stranded check
skips drag and drop: nothing while the list has an active drag or drop, and no
recognizer whose type names `Drag` or `Drop` (their autoscroll tracks a session,
not touches).
This replaces the Debug-only `transcript_interaction_invariant` assertion: a
Debug build on a phone now recovers and logs rather than crashing. Unknown
overlays and gesture winners are still never reset because scrolling didn't
move, and a phone export is still needed to tie the incident to an owner.

`transcript_touch_blocked`, `transcript_touch_dead_drag` and
`transcript_touch_recovered` go to the Diagnostics journal too, and every dead
drag carries `container=[…]` (the drawer's flags and pan, and the page stack's
depth, pop state and back pan). A touch on a shown list that `isTopPage` rejects
is followed to log only (`kind=not_top` with its reason); a recognizer already
mid-gesture at touch-down is marked `:stale` and doesn't hide the drag. The
background work panel gates its whole subtree on `stage == .panel && isPresented`,
so no close path leaves its glass taking touches.

### Composer catchers

A hosting view takes every touch in its bounds, even where its SwiftUI content
takes none (`PlusMenuTouchLifetimeTests` reproduced it). The photo sheet drawn
over the keys fills the keyboard's window, the whole screen, so its host now
takes touches only while the sheet is open (`KeyboardBandBridge.takesTouchesOverKeys`),
not while it folds away; its watchdog releases a folding host that still takes
them. The composer's 4,000 pt dismiss area mounts for autocomplete only while
its rows are drawn, never while a request panel or a call's rows hold the glass
(`ComposerDismissTarget`). `ComposerMorph.open()` and `close()` clear a pending
fold, so the morph is never left open but not `isOpening`.

## Phone diagnostics

`TranscriptTouchSafety` shares Touch Probe's passive window recognizers. In Debug
and TestFlight, without opting into recording, a touch inside the settled top
transcript's viewport that hits elsewhere or finds a disabled list/ancestor/pan
logs `transcript_touch_blocked`. It
records both hit and list ancestor chains: types, frames, alpha, presentation
opacity, hidden/interaction flags, scroll and pan enablement. It reads no message
text or accessibility labels. Reports are bounded to a burst of three, then one
every five seconds, gating accessibility inspection before it runs and stopping
child enumeration when the traversal budget is exhausted. Recoveries by the
safety net above log `transcript_touch_recovered`, also in the export.

Coverage has deliberate limits: visible controls, covered/background pages,
presented modals, open/moving drawers and Catch Up are excluded. Cross-window
matching requires the same scene; a remote keyboard's separate scene is not
covered. A gesture that wins after the transcript received the initial hit needs
the optional detailed Touch Probe, not the blocker watch alone.

After a freeze, export **Settings → Developer → Troubleshooting → Share → Text**
before force-quitting. JSON works too. This includes recent interaction logs even
when recording was off; problem-report bundles include them in `app-log.txt`.
For gesture disputes, enable **Record Diagnostics** and **Touch Probe** before
reproducing, then share the same export. See [motion-tooling.md](motion-tooling.md#7-touch-probe-opencodediagnosticstouchprobeswift).
