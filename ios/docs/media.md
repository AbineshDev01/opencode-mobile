# Media, files, and links

Full-screen media, the file viewer, and reply link previews. Read before touching
`OpenCode/Media/`, `FullscreenViewer`, `OpenCode/Media/LinkPreviews/`, or `SiteIcon.swift`.
Tool images in the transcript are in [transcript.md](transcript.md#row-types); link
preview layout and metadata sources in [link-previews.md](link-previews.md).

## Files the agent names (`FullscreenViewer`)

One reducer selects a page, owns document navigation and presents the drawing editor.
Session images and videos share a gallery in transcript order. A swipe never starts an
outside-project read: only an explicit file tap opens it, or the row can supply confirmed
pixels. Share on a confirmed image uses those pixels rather than rereading the path.
Documents open on their own. Their visual links open in the session snapshot taken
when the viewer opened; Back returns to the linking document. Only the tapped link
resolves relative to that document; siblings keep their session paths. File reads and
native renderers supply content, not another viewer or set of actions.

- Openable: local Markdown links, path-like inline code (last component needs a known
  extension or file name), file tool rows, and sent attachments. Media and documents
  also get `AgentFileCards` under the paragraph that first names them; code paths stay
  inline links.
- Reads go through `GET /api/fs/read` scoped to the session directory, or to the file's
  own folder outside it (`~/…` expands via `/Users/<name>`, `/home/<name>`, `/root`, or a
  single lazy `GET /api/location` lookup; `:line`, `:line:col`, `:line-end`, and `#L12C4`
  suffixes strip before reading and focus that line in the code viewer). When an explicit
  tap on a relative path or bare name 404s at the session root, `AgentFileLookup` tries up
  to two matching paths from the session's tool calls/working directories (in-session
  first) and then one `GET /api/fs/find` in the session directory when unambiguous.
  Outside-project reads run only on an explicit tap, never for prefetching or thumbnails.
  Not-found and unreadable file states show the tried path in monospaced caption text.
  A failed image shows “Couldn’t load image” (tap retries; hold offers Try Again and Open).
- Machine paths (`lnx:/home/kit/a.mp4`, `win:C:\Users\kit\a.png`, `mac:~/a.png`,
  `wrk_01JQ7:/workspace/a.txt`; `MachinePath` mirrors opencode's `parseMachinePath`,
  pinned by its shared cases in `OpenCodeTests/machine-paths.json`) name files on
  computers and workspaces paired with the server. They read through
  `GET /api/experimental/machine/file/read` (ranges and validators like `/api/fs/read`),
  start no location, so they load like project files, and Session Media checks them
  against their folder's
  `GET /api/experimental/machine/file/list`. A document opened from a machine resolves
  its relative links on that machine.
- Video and audio stream (`StreamingFileLoader`) only when a range probe answers 206;
  otherwise download with progress. If an `AVPlayerItem` fails mid-stream on a non-404,
  non-auth range error, `FullscreenViewerFeature` falls back once to a full download.
  Playback holds `AudioSessionOwner` until the viewer stops or is released, so a
  delayed call teardown cannot deactivate it. The last audio holder deactivates.
  Activation and release run off the main thread (`MediaPlaybackAudio.perform`), and a
  player joining a call or dictation keeps their `.playAndRecord` category instead of
  switching it to `.playback`.
- **Inline audio player (`InlineAudioCard`, `InlineAudioPlayerController`,
  `OpenCode/Media/AgentFiles/InlineAudioPlayer.swift`,
  `OpenCode/Media/AgentFiles/InlineAudioCard.swift`):** Audio references
  (`AgentFileReference.Kind.audio`) in `AgentFileCards` render full prose-column-width
  Refined Hairline (Option B1) inline cards stacked in mention order, while videos and all
  other file cards stay in their unchanged horizontal strip. The plain
  `@MainActor @Observable` controller lives behind `@Dependency(\.inlineAudioPlayer)`
  (no TCA stores in cells), coordinates a single active clip across the transcript
  (starting clip B pauses clip A and remembers its resume position and duration), reuses
  `ViewerFile.resolveRequest` / `probeWithFallback` / `download` (including lazy
  transcript tool-target and unique `/api/fs/find` fallback on 404), `StreamingFileLoader`,
  and `FilePlayback.playbackFailure` (with one-shot fallback to download on non-404/non-auth
  mid-stream failure, and memory-only `SessionMediaTileLoader.cached` duration lookup —
  never eager background reads), and shares `AudioSessionOwner` / `MediaPlaybackAudio`
  off the main thread (keeping `.playAndRecord` when joining an already-active call or
  dictation; gated by an incrementing `activationToken` across pause/resume). Playback
  pauses and releases its `AudioSessionOwner.Holder` on user pause, completion, failure,
  `AVAudioSession` interruption (`.began`) or route disconnect (`.oldDeviceUnavailable`),
  external `AVPlayer.timeControlStatus` pause, app/scene backgrounding, session switch or
  transcript disappearance, or a peer `AudioSessionOwner` holder activating (a starting
  voice call, dictation, or fullscreen `FilePlayback`). Tapping the filename/top row or
  choosing **Open Fullscreen** from the context menu pauses inline playback and opens
  `FullscreenViewer`. Play/Pause uses a 36 pt circular tonal control inside a 44 × 44 pt
  `.openCodeTapTarget()` with a `.tap` haptic; the scrubber is a rounded capsule bar
  (`3.5 pt` rest, `6.5 pt` dragging on `Motion.press`, no bead thumb) driven by a UIKit
  horizontal-only `UIPanGestureRecognizer` + `UITapGestureRecognizer` overlay with an
  embedded `DrawerPanExclusionSpace` (arbitrating cleanly against vertical scroll, drawer
  swipe, back-swipe, and `.cancelled`/`.failed` resets) and VoiceOver
  `accessibilityAdjustableAction` attached only when duration is known. Errors show
  sanitized “Couldn’t play audio” (never raw `Error.localizedDescription`). Covered by
  `InlineAudioPlayerTests`.
- Text up to 16 MB (`AgentFileLoader.maxTextBytes`) opens in the code viewer at any
  `:line`: small files (`<= 64 KB`, `<= 1,500` lines, `longestLineBytes <= 1,000`) render
  numbered `AgentCodeView` rows, while larger or long-line files (and large pastes in
  `PastedTextViewer`) format minified JSON, fold paragraphs over 4 KB, and highlight up to
  a 128 KB prefix off the main actor (`AgentTextDocument`, `SyntaxHighlighter.applyHighlighting`)
  before rendering in a read-only TextKit 2 `UITextView` (`AgentLazyCodeView`). Both
  transcript code blocks and the file viewer share `SyntaxHighlighter.maxHighlightedLineUTF8Bytes`
  (1,000 bytes, above which a line renders plain) and `SyntaxHighlighter.maxHighlightedUTF8Bytes`
  (128 KB per highlight call). Images zoom like transcript images (Quick Look when UIKit
  can't decode); everything else opens in Quick Look. Media plays in a dark room
  (`isMedia == true`); code, Markdown, and document sheets follow the live window
  appearance and the app's Appearance mode setting.
- A file opened again never waits on the network for what's already here: a file
  already downloaded (not video or audio, which stream, nor a media blob) shows from
  its copy in Caches without the range probe (`ViewerFile.cachedCopy`, `open`), then
  one conditional read (`If-None-Match`/`If-Modified-Since`) follows in the
  background: 304 keeps what's shown, a changed file replaces it, a 404 shows Not
  found, and an offline failure keeps the copy. Within one viewer, a page swiped
  back to keeps what it loaded.
- Every opened file has Share. A streamed file downloads its copy only when Share is
  tapped, keeps playing meanwhile, and opens the share sheet when it lands.

`VideoPage(player:)` borrows the selected player, including its existing file
loader. Pinch or double tap switches between fit and fill; AVKit keeps its transport and PiP
controls at their native size. `PhotoLibraryClient.playerItem` resolves library
movies without asking for broader Photos access. `VideoFrameCapture.capture(from:)`
pauses that same player and returns an upright, uncropped image for the drawing
editor. Draw stays disabled until the current player item is ready to play. If capture
fails, the viewer shows “Couldn’t capture frame” and leaves the editor closed.
Deselecting the movie cancels capture without an alert; its poster
is never a fallback.

## Session Media

**Media** in a session’s `…` menu, or the Media row in the Session sheet (which it
replaces), opens a sheet listing what the session shared as cards, newest first,
under **Media / Files / Links** (in that order; Media is the default and there is no
mixed view) (`SessionMediaFeature`, `SessionMediaView`, `OpenCode/Media/SessionMedia/`).

- What counts (`SessionMediaIndex`): sent images and files (path references, inline
  files, pastes), tool images, media and documents a reply names (its `.files` cards
  and local Markdown images), files a completed tool read or wrote when they earn a
  card (code paths don’t), and the links reply previews would show
  (`LinkPreviewExtractor.labeledTargets`, so private, tailnet and signed URLs never
  appear) from replies and sent text, titled by their Markdown label. Each thing
  shows once: an image by its blob, a file by its path (relative paths resolved in
  the session folder), a link by its normalised URL.
- **Media / Files / Links** are pages side by side (a `TabView` page style, as in
  the photo viewer): a sideways swipe follows the finger to the next tab; a tap
  in the segmented control swaps the content on the next frame, with no slide or
  cross-fade (only the control's highlight moves).
- Media has a **Tiles / List** toggle in the navigation bar's leading slot (an icon
  showing the layout a tap switches to; VoiceOver reads “Show as List”/“Show as
  Tiles”, value the current layout), shown only on Media; Files and Links have
  none. The layout changes at once, without content animation. Tiles is the
  default; the choice (`SessionMediaFeature.State.mediaLayout`) lives as long as the
  sheet, so it holds across the viewer and the other tabs. Both layouts show the
  same items in the same order (`mediaItems`; the tiles are its months) and open
  the same gallery. Lists are flat, full-width plain rows with the system's
  highlight and separators inset to the text. A file row shows the picture its tile
  read (an image's pixels, a video's frame), from memory only; the list redraws
  its rows when switched to, so pictures the tiles read meanwhile appear.
- **Tiles** are a grid (`SessionMediaGrid`, `SessionMediaTiles.swift`): a
  collection view of square tiles in adaptive columns at least 104 pt wide (three on
  a phone) with 3 pt gutters, under month headers pinned while their month scrolls
  (quiet footnote headers in secondary gray, like the model picker's;
  “This Month”, “October”, “December 2025”: `SessionMediaMonth`, from the time an
  OpenCode message ID carries; a row with none joins the month before it). Tiles
  show real previews where there are any: a held image’s thumbnail, an image file’s
  pixels, a video’s frame with ▶ and its length; audio has its own tile, a still
  waveform drawn from its name over a tint with ♪ and its length.
  `SessionMediaTileLoader` reads those one file at a time (on `CoalescedReadQueue`,
  remembered for the run): only media inside the session folder (an outside path
  boots another server location, so it’s read only when opened), never on a
  constrained path; a streamed asset reads just the bytes a frame and a length
  need, and a file that can’t stream is downloaded only up to 25 MB. Files and
  Links stay lists of cards.
- Which filter (`SessionMediaItem.category`): **Media** is images, video and audio
  (images the session holds, and image, video or audio files by path); **Files** is
  documents (PDF and the rest), other files and pastes; **Links** is web links. A
  sent file whose bytes live only in the media store (no path) is a file: the file
  reader can’t stream it.
- Only files that are there: each file a reply or tool named inside the session
  folder is checked once a sheet, at most four at a time, with a two-byte read
  (`AgentFileCheckClient`). A 404 leaves it out, so no tile or card opens
  “File Not Found”; a bare name that isn't at the root is looked up with
  `/api/fs/find` and opens the one file with that exact name (none or several
  leave it out); it then shows under that path, once, even if the session also named it by that path. Other failures, a failed find included, keep it. Files outside the folder aren't read up
  front (that starts a server location for their folder), and sent files aren't
  checked. An item shows until its check says it's missing.
- Hidden stays hidden: rows from a staged undo’s message on (`revertMessageID`)
  and failed sends’ bubbles are left out, as on screen.
- It starts from the rows the screen holds and, if the session goes back further,
  reads older `historyPage`s itself (never into the transcript), at most 8 pages
  (640 messages); a cap says “Earlier messages weren’t searched” and a failure
  offers Try Again. Reads end when the sheet closes.
- Tapping media opens the shared full-screen viewer (`FullscreenViewer`) above the
  sheet on that item, with the session’s media as its pages
  (`SessionMediaGalleryPlan.preview`): swipe forwards and back through just the
  session’s images, video and audio, newest first. Images the session holds page
  like transcript images (only the tapped one comes with its thumbnail's pixels);
  image, video and audio files are file pages, so they stream and play as from a
  reply, and the viewer stops a page's playback when it's left.
- Files open in the file viewer (Quick Look for a PDF), pastes in
  `PastedTextViewer`, never the gallery. A sent file with only a `media:` blob opens
  nowhere, as in the transcript. A link closes the sheet and opens as a reply’s link
  does (`linkTapped`: apps, the in-app browser or Safari). Image cards read
  thumbnails only (`MediaReferenceResolver`); file cards read nothing.
- Flights start from, and land in, the tapped tile or card: a held image from its
  thumbnail by its own ID, an image file with its tile picture by the file viewer’s
  ID (`file:<path>`, which the tile and card also register), and a video or voice
  note by zooming its page out of the tile;
  `MediaZoomSources` prefers a source in the frontmost presented layer over the
  transcript under it.
- `SessionMediaTests`; lab checkpoint `session-media` (three months of photos, tool
  screenshots, image files, three videos, two voice notes, a PDF, a paste and links; stage its undo with
  `POST /api/session/ses_approval_root/revert/stage {"messageID": "msg_lab_media_undo"}`).

## Drawing on a full-screen image

Tap the image to show its controls, then tap **Draw on Image**. The editor fits
one image inside its canvas; a finger or Apple Pencil draws rounded strokes.
Red is selected initially. Choose a swatch to change subsequent strokes, or
Undo to remove the last one. **Add to Prompt** flattens a new JPEG at the
composer’s image-size limit and returns to the draft without sending it.
Cancel returns to the original viewer; a changed drawing asks before discarding.
This works for gallery images, pending photos, decoded image files and frames
from the selected movie, not Quick Look documents, and only while the composer takes attachments.
Draw waits for the full-size original and stays off if it fails to decode.
The image is an attachment for the session that opened the viewer, added like
a pasted image (`takesPasteAttachments`): a send waiting on uploads takes it
along, and after a send it starts the next message. If that session’s screen
has gone, its composer is answering a pending request, or the image can’t be
made, the editor says so and keeps the drawing.

`ImageDrawingFeature` owns the editor (strokes, ink, undo, the discard
question, the export and its cancellation), presented from
`FullscreenViewerFeature` (`drawing`) for both gallery and file pages. The UIKit canvas samples touches and draws the live
stroke; only a finished stroke reaches the reducer.

## Image Previews

Shipped for everyone after R-72 approval (OC-273, D-49 option 4). There is no
Experimental switch; the old `experimental-image-previews` preference is ignored.

Opening holds are weak and belong only to visible, settling viewports with mounted
image markers. A text-only or hidden session, a settled viewport, or a deallocated
controller cannot keep another session’s gallery waiting. Visibility passes release
holds even when no marker remains to ask for the visible rectangle.

The images a reply names preview under the block that first names them (`AgentImageGallery`, `AgentFiles/`): images in the session's folder in a bento (`AgentImageBento`, below), a file outside the folder (or deferred under Low Data Mode / expensive Low Power Mode until tapped) as a **Tap to load** card that is never read before the tap (`AgentImagePreviews.allow`, `AgentImagePreviews.isDeferredByNetwork`), a path whose read answers 404 as a muted **Not found** card (a Markdown `![](…)` image outside the folder waits for a tap the same way, `MarkdownImage.outsideFile`) with its path, and other files, unreadable or over 25 MB images as file cards. Automatic background probes and pixel prefetches set `allowsConstrainedNetworkAccess = false` (`AgentImageDownload.Failure.constrained`, never retried automatically; a refused recheck leaves the new sighting unconfirmed so tapping fetches the current file). Network-deferred cards announce “Deferred for Low Data Mode” (distinct from “Outside the project”), retry bounded when `NetworkPathMonitor` reports an unconstrained path, and allow constrained access immediately when tapped (**Tap to load**) or opened in the file viewer.

Reads follow what's on screen, not what's mounted (a reply's blocks are laid out eagerly in one cell): each preview carries an `AgentImageMarker`, and the list (an `AgentImageViewport`) marks on every scroll and layout which markers lie within half a screen of the part between the header and composer (`AgentImageVisibility`); only those hold a read (those inside the visible part ahead of the margin's), and only those hold pixels (pinned while on screen; off screen, a tile shows its placeholder and the image lives only in the cost-limited cache, and pixels it let go are owed to every place until a read brings them). Nothing counts as on screen until the session's opening has settled, so previews never change cells while the list lands. `AgentImagePreviews.shared` reads with `GET /api/fs/read` through its own ephemeral session with no URL cache (`AgentImageDownload.session`), three at a time, each read a generation (a cancelled read stays counted until it ends, and neither it nor its late shape touches its replacement), letting go of one nobody waits on half a second after it leaves the screen. Each place an image is named is a sighting (`AgentImageSighting`: the reply and the path, also its media ID, so two replies fly from their own thumbnails): a new place rechecks the file (sending the server's ETag/Last-Modified when it gave any, a 304 keeping what's shown) while the pixels already read stay up (`rechecking`; a tap then opens the viewer, which reads the file itself), since agents overwrite renders in place; a missing or unreadable file is tried again in a new place (it keeps its marker on its card), a read that failed on the way (a recheck too, which stays unconfirmed) is retried after 2, 8 and 30 s while on screen, and a file found gone loses its pixels; full screen pages only through images read and confirmed for the reply.

Shapes come first: as soon as a reply names an image (its gallery mounting, streaming included, not when it's on screen: the shape decides the layout around it), `AgentImagePreviews.probe` reads only its first bytes (`AgentImageProbe`: `Range: bytes=0-131071`, which V2's `/api/fs/read` honours, with `If-None-Match` for a remembered shape's ETag; through its own ephemeral session and connections, so it never waits behind pixel reads; once per image per run), stopping as soon as the header gives the shape; a 404 is Not found at once. `AgentImageDownload` also reads the shape from its first bytes (`AgentImageHeader`: ImageIO's incremental source with EXIF orientation, PNG/JPEG header fallbacks), looking only at the first 256 KB of a growing read so a long transfer never copies its buffer out again; a header past that point is read from the finished file. It decodes at most 2048 px once the file lands. Shapes read before are remembered (`AgentImageSizeCache`, hashed server and path, 600 entries; lab runs without the transcript disk cache keep none), read off the main thread once when the cache is made (at launch: a view body only ever reads memory), so a revisit opens at its final layout. An image whose shape isn't known yet is held out of the layout, its gap above too (`agentImageGap`): the text around it lays out as if it weren't there, and it enters once, at its own size, on the row's growth. Only past `AgentImagePreviews.shapeDeadline` (700 ms: a probe on a 180 ms link, with a new connection's handshakes, answers in about 550 ms; past that the server itself is slow) does a placeholder stand in (`Entry.overdue`), at a remembered shape or one its name suggests (`AgentImagePlan.guessedAspect`: screenshots tall, banners wide, icons square, else 4:3), taking its own shape in one more growth when it lands. An image with a shape is a quiet placeholder at its exact frame (fading in on `Motion.swap`'s fade in, `AgentImageAppearance`; a small spinner, faded in on `Motion.swap`, only after 0.9 s) whose pixels cross-fade in over `Motion.dim`'s length, on the shared stagger (`MotionRole.staggerDelay`) from when its bento was decided (`AgentImagePixels`, `AgentImagePreviews.pixelsNotBefore`; both are `TimelineView`s that stay mounted when the fade ends, since SwiftUI animations don't run reliably in the list's cells and a rebuilt view flashes); under Reduce Motion both take `Motion.reduced`'s fade, all at once.

Images enter in batches (`BentoBatch`, per gallery place): a batch is decided once every image in it has a shape and, while its block is still the growing tail of a streaming reply (`agentImageGathering`), not before `bentoGather` (the shape deadline) has passed, so a paragraph naming three images lays them out together. Once decided its arrangement never changes (`settleBento`, `bentoRevision`); images named later form their own bento below it. Nothing moves inside a bento once laid out. A probe never overrides what a full read since learned (`noteRead`), and an image held again (a card whose retry starts without a shape) gets a fresh deadline. Previews keep the order they're named in: each batch's run of shaped images is a bento of its own, cards between (`AgentImagePlan.segments`). The bento (`AgentImageBento`) picks the arrangement that crops least and stands closest to a comfortable height: one image full width (a tall one keeps its shape, leading, at most 360 pt); two side by side, or stacked when both are very wide; three as a hero beside or above two; four or more as rows of two or three (a row of one only for a wide image). A multi-image bento is at most 1.2 × its width and 600 pt tall; a tile crops at most gently, and one that would lose more than 30 % is fitted whole (a tap always shows the whole image). Outer corners are the transcript cards' (`TranscriptTunables.cardCornerRadius`), inner corners and gutters 4 pt (`AgentImageTunables`, in the Tuning Panel with the grow spring).

A layout change is announced before it reaches a view (`onLayoutChange` → `imageContentRevised`), marking its row in `revisedRows`: only such a row grows on `RowGrowth` while a session's 0.75 s opening settles (a catch-up's rows still land); an image row grows on a critically damped spring (`RowGrowth.springDuration`, on `Motion.layout`'s duration, slowed so it never outruns arrivals) instead of the text ease, and as it grows each gallery reports its own height change and the list publishes the row's progress (`AgentImageRowGrowth`, shares easing by the row's own fraction whatever their signs), so a block below images is drawn up by what they still have to grow and an image's block revealed by its own through the same linear soft edge as streamed text (`AgentImageGrowthHoldModifier` with `AgentImageGrowthEdge`, drawing only; the row's last block cuts hard, since the cell's own soft edge is there): the text below an image holds still while the row's edge eases, like the rows below. Tiles fly full screen through `MediaPresenter` and swipe through the reply's loaded images in order (`agentImageSiblings`).

The `images` lab checkpoint (ranges and ETags on, like V2) has a trickling read, a slow transfer whose header answers at once (`slowbody`), one on a silent server (`wait`; released early with `POST /lab/files {"releaseImages": true}`), one outside the project, a missing path and a PDF; `POST /lab/image-reply` appends a reply naming images never seen (one on a server silent for 3 s; with `{"count": 1|2|3|4|6}`, that many fresh shapes for a bento, as in the `images-bento` checkpoint), and `POST /lab/files {"latencyMs": 180}` delays every file read like a link's round trip; `AgentImagePreviewReadTests` (rechecks, retries, generations, the read limit), `AgentImageProbeTests`, `AgentImagePreviewTests` (bento arrangements, decided batches), `ImagePreviewLabTests` (`testBentoStills`, `testCompareImageBento`) and `MotionAuditTests`' `testNamedImagesWithPreviews…`, `testNamedImagesOnASlowLink` (which attaches each probe's time) and `testImageBentoOnAFastLink`/`…OnACellularLink` (image tiles traced as boxes: no pop, reshape, jump or reversal) cover it.

## Full-screen media (`MediaPresenter`)

### Image links

The transcript adds up to three unique thumbnails per message beneath prose blocks containing
direct PNG, JPEG, GIF or WebP URLs (bare or Markdown links). The original links stay
usable while loading and on every failure. The thumbnail fits the full image at
at most 220 pt (`transcript.images.linkMaxHeight`) and opens the existing zoom viewer.
Explicit `![alt](url)` images keep their existing path.

`ImageLinkPolicy` waits for a growing block’s trailing link to finish and keys each
thumbnail by row, block and exact URL. `AgentImageVisibility` starts loads only near
the viewport. `ImageLinkLoader` coalesces requests and serializes downloads across
hosts through `CoalescedReadQueue`, shares `DecodedImageCache`, and suppresses real failures
for 30 seconds. Leaving the viewport cancels that waiter immediately; the last waiter
cancels the transport, freeing the serial slot. Queued cancellations never start a read.
Cancellation and constrained-path deferrals are never failure-cached. Downloads
reuse `AgentImageDownload` and `CancellableTaskGate`, stop at 25 MiB, require an
`image/*` Content-Type before accepting the body, and use the cookie-free,
no-redirect `LinkPreviewTransport` session. Low Data Mode and large-prefetch
deferral keep the plain link. There is no metadata or icon service call for tailnet URLs.

Header dimensions reserve the aspect-fit height through the existing agent-image
row-growth path. The thumbnail group reports height deltas by block; image-bearing
prose blocks clip their own growth and later blocks follow the row's lift. ImageIO
downsamples pixels to a 1,200 px long edge before caching (the viewer uses this preview).
The experiment flag and height cap travel in `TranscriptLayoutTuning`; hosted cells
observe neither shared settings nor live height tunables. Bare links require an explicit
scheme, and a single reused detector plans the message before rendering its blocks.

The opt-in permits public image URLs under the existing URL policy and HTTPS
`machine.tailnet.ts.net` URLs, including custom ports. Credentials and signed query
parameters remain excluded. It does not change page metadata’s public-host policy.
`ImageLinkPreviewTests` covers detection, MIME rejection, caching and streaming identity;
the `image-links` lab fixture supplies synthetic images without contacting public hosts.
Its `/lab/files {"holdImageLinks": true|false}` gate synchronizes delayed arrival;
headers precede body pixels so the comparison records row growth as well as the viewer.

Markdown and attachment images share a hard 48 MiB decoded-pixel LRU cache
(`DecodedImageCache`, `bytesPerRow × height`), separate from the named-file preview
cache. An application memory warning purges its entries and cost accounting.
Oversized originals remain available to their visible owner but are never
cached. Both input paths bound Markdown image data to 25 MiB; cached keys are hashed.

Attachment rows (user strips, tool mosaics, composer chips, queued messages, the sent
image flight) show thumbnails (`MediaReferenceResolver.thumbnail`,
`ImageDownsampling.thumbnail`): ImageIO decodes them at once, bitmap-backed so Core
Animation never decompresses them on the main thread, at most 1,600 px on the long edge
unless that leaves the short edge under 800 px (a square crop of a tall image stays sharp).
A thumbnail keeps its original's point size (its scale is under 1), so layouts, aspect
ratios and zoom flights are unchanged, and it's cached under its own `thumb:` key, never
over the original's. Multi-image tool mosaics (`ToolImageMosaic`, `images.count > 1`)
use a smaller 640 px long-edge bucket (`ImageDownsampling.mosaicThumbnailLongEdge`,
320 px short-edge floor clamped at 1,600 px, cached under `thumb-tile:` so single-image
and viewer `thumb:` lookups never receive a 640 px tile), read cache-only thumbnails
(`MediaReferenceResolver.cachedThumbnail`) plus EXIF-oriented header dimensions
(`MediaReferenceResolver.headerPixelSize`, cached in `DecodedImageCache` separately
from pixel bytes) in `View.body`, and decode tiles asynchronously off the main actor
through `ThumbnailDecodeLimiter` (4 concurrent decodes). Other inline bytes already in
memory decode on the spot (no placeholder frame); loaded bytes decode off the main actor.
Markdown images keep their originals (the viewer and drag use the same image) and decode
them off the main actor before drawing.

The viewer, Photos save, and Share keep the original resolution. A viewer page opened from
a row starts on that row's thumbnail (`Page.original` holds the bytes) and takes its
original once decoded off the main actor (`originalDecoded`); Save and Share decode the
original themselves if it hasn't arrived. Pages compare images by identity, never pixels.
Draft and transcript photo siblings with inline bytes or a blob address enter the gallery
without decoding; selecting one (including after removal) loads it. The pager tags a
stable container per media ID so replacing a loading indicator with the original does
not replace the tab during a swipe. The selected page and
its immediate neighbors keep decoded originals for swiping. Farther pages release pixels
that can be loaded again from bytes, a blob or an image source. Late loads for a page
that is no longer selected are ignored. File snapshots, movie posters, thumbnails with
unconfirmed or failed originals, and images without a reload source keep their pixels.
The agent file viewer decodes images at most 16 MP (`ImageDownsampling.viewerImage`); Share
sends the downloaded file. This bounds retained cache pixels, not visible images or the
transient cost of decoding an original.

### Media references

Always on (graduated from the `media-references` experiment, t570). The app opts into the
server's content-addressed media store; the server's `experimental.media_blob` config decides
whether to use it, and servers without it keep sending inline base64:

- `OpenCodeClient.applyCapabilities` adds
  `X-OpenCode-Capabilities: experimental-media-uri` to requests on the client transport.
- `FilePayload` and `ToolContentPayload` decode
  `uri: "media:<64-hex-sha256>"` (`bytes`, optional `width` and `height`) and
  `[media unavailable: …]` placeholders across user image and file attachments, tool
  image mosaics, and `/api/session/:id/inbox` pending inputs, while keeping inline base64
  working unchanged.
- `MediaReferenceClient` (`MediaReferenceLoader`, `CoalescedLoaderActor`) fetches blobs
  from `GET /api/experimental/media/:hash` under `NetworkRetry`'s GET policy through a
  dedicated ephemeral session (`OpenCodeTransport.media`, `urlCache = nil`,
  `.reloadIgnoringLocalCacheData`), caching raw bytes globally by content-addressed hash
  in memory and on disk (`Caches/media-references/<hash>.blob`). The disk tier holds at
  most 256 MiB: a write past it deletes the least recently used blobs (a disk read touches
  a blob's modification date, ignoring metadata files) until a quarter is free, reading only file metadata. Every
  blob there came from a server; unsent composer photos live in the draft store. EXIF-oriented
  display pixel sizes are recorded off the main actor into an `AgentImageSizeCache`
  (`Caches/media-references/sizes.json`, warmed at launch off the main thread; disabled in
  diskless lab runs) so revisited or evicted `media:` mosaics resolve exact aspect ratios
  on frame 1 without disk I/O in `View.body`. An
  application memory warning drops the memory tier (the disk tier, image sizes, and per-server 404s stay). Synchronous lookups
  (`cachedData`, `cachedSize`) read only in-memory state; disk reads run off the main thread in
  `load(server:hash:)` before publishing to views or hydrated composer restores. Cache
  hits need no network traffic or `If-None-Match` revalidation because hashes are
  immutable. Each load logs the 12-character hash prefix, byte count, HTTP status, and
  cache hit/miss to `AppLog.network` (never raw bytes).
- When `GET /api/experimental/media/:hash` answers 404 or a message/inbox/tool payload
  contains `[media unavailable: <name> (<mime>)]` (or `[media unavailable: <mime>]`),
  transcript thumbnails, tool mosaics, file chips, queued inbox rows, and
  `FullscreenViewer` render a clear **Media unavailable** state showing the file name
  (`MediaAttachmentUnavailableView`). A file chip that isn't plain text never downloads
  its blob: it probes with `If-None-Match: "<hash>"` (the server's ETag is the hash, so a
  blob it still has answers 304 with no body), remembering the answer per server; a
  plain-text chip reads its text off the main actor. HTTP 404 negative results are cached per server in
  memory only and are never persisted across launches. Transient failures clear their
  error state on **Try Again** so the loading task mounts and retries.
- A pathless `video/*` file with a valid `media:` URI in a user message or tool result
  opens from its chip in the session gallery. The chip probes availability, not pixels;
  the selected movie reads its authenticated blob URL, not a workspace path inferred
  from its name. A 206 range response permits streaming; without it the viewer uses
  the file download and size-confirmation flow. Missing movies keep a named unavailable
  page, not a drawable poster. Inline video data without a blob address is not a movie source.
- When a message whose attachment arrived as `media:<hash>` is restored to the composer
  (`Revert to Here` / `RunErrorState.restoredPrompt` / `stageRevert`) or re-sent from the
  outbox, `OpenCodeOutgoingAttachment.promptURI` resends `uri: "media:<hash>"` in
  `POST /api/session/:id/prompt`.

- Images and video fly out of what was tapped over the session, the Photos way. Opening
  an image dismisses the keyboard; the status bar turns light over the dark room and hides
  while the photo viewer's controls are hidden.
- An image moves as one flight view above the content, from the thumbnail's exact frame
  and corner shape onto the full-screen frame `MediaZoomScrollView` reports (`mediaFrames`;
  never assume the screen's fit or a safe-area-clamped SwiftUI geometry rect), hands off
  synchronously with the page's `UIImageView`, and lands home in the thumbnail's shape.
  The thumbnail's frame is read from the presentation tree (`sourceFrame`), so a container
  still animating (the composer riding the keyboard down) is left from where it's drawn.
  Home, the flight stays two display frames after the thumbnail is shown again, so a
  SwiftUI thumbnail's next update never leaves a frame with neither on screen.
  `-lab-media-trace` samples each phase from its starting frame, with timestamps.
- The viewer's motion is on the shared roles (`docs/motion.md`): it opens on
  `Motion.surface` over a `Motion.dim` backdrop; it flies home on `Motion.flight`, or with
  nowhere to land carries on down on `Motion.panelClose`, both carrying the flick's speed
  and neither bouncing; a drag let go short springs back on `Motion.panelOpen`, whose slight
  bounce keeps the Photos cushion; the chrome and status bar fade on `Motion.swap`, or on
  the flight's own role while one is under way.
- `FullscreenViewer` (`FullscreenViewerFeature`) opens showing only the photo on
  a black background (or with controls visible when VoiceOver is running). A single tap
  (`require(toFail: doubleTap)`) toggles the controls with a quick fade: a top-leading
  circular Liquid Glass **Close** button (`.buttonStyle(.glass)`), the photo's name at the
  top centre when it has a real file or attachment name (never a generic placeholder, and no
  `"1 of N"` count), and a bottom-trailing Liquid Glass capsule with **Save to Photos**
  (`PhotoSaveClient`, add-only Photos permission with `.success` / `.error` haptics) and
  **Share** (`ImageShareClient`, system share sheet). Controls mount only while shown (or
  when VoiceOver is running), so hidden chrome is not exposed in accessibility, and fade
  out during a dismiss drag (without toggling the status bar).
- Composer photos open the same viewer with controls showing, a detail line under the
  title (format, pixels, bytes: `Page.detail`) and a bottom-leading **Remove**
  (`allowsRemove`, `.delegate(.removed)`); removing the last page discards the viewer
  (`MediaViewerState.discard`, a fly-out with no target) instead of flying home. See
  [composer.md](composer.md).
- Sources are real UIKit views registered by media ID (`MediaThumbnail`,
  `mediaZoomSource`), hidden by ID while their media is up (reloaded cells too). The
  collage's “+N” tile stands in for pages behind it.
- Drag down follows the finger (shrinking toward 0.6); past 120 pt or a flick flies home,
  shorter springs back, a new drag catches the spring (`MediaDismissDrag`). The pan is
  UIKit on the presented controller, never starts on a zoomed image, and the pager waits
  for it to fail.
- Zoom uses a `UIScrollView` per page (`ZoomableImagePage`, `MediaZoomScrollView`), never
  hand-rolled gestures: fitted at scale 1, centred with `contentInset`s
  (`MediaZoomGeometry`). At fit its pan never begins; zoomed, a drag from a side edge
  heading out turns the page (`handsOffToPager`). Double tap zooms about the tap; VoiceOver
  gets Zoom In/Out. Pages left behind return to fit; size changes keep zoom and centre.
- The system zoom transition is only for documents (Quick Look, code, Markdown).
- Reduce Motion cross-fades; VoiceOver escape dismisses; Close/Done stay.
- `MediaDismissTests`, `testZoomedImageSettlesInsideItsEdges`, `-lab-media-trace`.

- **Experimental Media Carousel & Filmstrip Scrubber (`ExperimentalFeature.mediaCarousel`, off by default):** Multi-image `ToolImageMosaic` and `AgentImageGallery` runs (`>= 2` images) switch to a full-bleed lazy horizontal peeking carousel (`MediaCarouselStrip`, `MediaCarouselLayout`, `MediaCarouselTunables`) keyed by a stable `stripID` with `960 px` tool-card thumbnails, no `+N` truncation, and `AgentImageVisibility` scroll notifications, keeping existing zoom-flight transitions and drag sources. In `FullscreenViewer` with `>= 2` pages and visible controls (staying anchored even while zoomed), `MediaFilmstripScrubber` renders a centered bottom thumbnail scrubber above the bottom bar (keyed by `page.id`); `MediaFilmstripTouchView` restricts hits via `point(inside:with:)` to the rendered thumbnail extent and `MediaPresentation.swift` (`gestureRecognizer(_:shouldReceive:)`) excludes filmstrip touches from `dismissPan`. Thumbnails prefer compact memory-cached thumbnails before `page.image`, only running off-main-actor decodes or in-project `SessionMediaTileLoader.load` while idle (`!isScrubbing`), and fire `.selection` haptics via `FullscreenViewerFeature.Action.filmstripScrubbed` / `filmstripTapped` on page changes. Covered by `MediaCarouselTests`.

## Link previews

Reply links show compact previews above Copy, and image links preview in replies;
the privacy, loading, caching and motion rules live in
[link-previews.md](link-previews.md).
