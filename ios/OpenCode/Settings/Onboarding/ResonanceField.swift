import ComposableArchitecture
import MetalKit
import SwiftUI

/// The Resonance onboarding's field: a lattice of needles that breathe around
/// the OpenCode mark and answer a finger (`resonanceCells` and
/// `resonanceFragment` in `ResonanceShaders.metal`). The scene is SwiftUI's
/// coarse description; the renderer springs its own channels toward it every
/// frame, so a change mid-flight retargets from where the field is, with its
/// velocity (`Field` in the design).
struct ResonanceFieldView: View {
  /// The coordinate space the field's touches are measured in: the full-screen
  /// ZStack names itself with this.
  static let coordinateSpace = "resonance.field"

  var scene: ResonanceFieldScene
  var input: ResonanceFieldInput

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    DotScopeMetalView(
      state: scene,
      fps: 120,
      isStill: false,
      isPaused: scenePhase != .active,
      isDark: colorScheme == .dark,
      makeRenderer: ResonanceFieldRenderer.make
    ) { renderer in
      renderer.scene = scene
      renderer.input = input
      return true
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

extension View {
  /// Attaches the field's touch: a drag from its first point, measured in
  /// `ResonanceFieldView.coordinateSpace`.
  func resonanceFieldTouches(_ input: ResonanceFieldInput) -> some View {
    modifier(ResonanceFieldTouches(input: input))
  }
}

/// The field's drag. A cancelled drag (a sheet or alert taking the touch, the
/// app leaving the foreground) never ends, so the touch also ends when the
/// gesture's state resets.
private struct ResonanceFieldTouches: ViewModifier {
  let input: ResonanceFieldInput
  @GestureState private var isTouching = false

  func body(content: Content) -> some View {
    content
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named(ResonanceFieldView.coordinateSpace))
          .updating($isTouching) { _, touching, _ in touching = true }
          .onChanged { value in
            if input.isDown {
              input.touchMoved(to: value.location)
            } else {
              input.touchBegan(at: value.location)
            }
          }
          .onEnded { _ in input.touchEnded() }
      )
      .onChange(of: isTouching) { _, touching in
        if !touching { input.touchEnded() }
      }
  }
}

/// The field's touch channel, one per screen: what the gesture calls on the
/// main thread, and what the renderer reads and drains each frame. A touch
/// records what happened; the renderer stamps it with the field's own clock on
/// its next frame.
@MainActor
final class ResonanceFieldInput {
  /// A ripple or wake sample waiting for the renderer to stamp it.
  enum Pending {
    case ripple(CGPoint, amplitude: Double)
    case comb(CGPoint, angle: Double, strength: Double)
  }

  /// Where the finger is and how hard it presses, as the renderer reads them.
  private(set) var finger = CGPoint(x: 195, y: 400)
  private(set) var pressTarget = 0.0
  private(set) var isDown = false

  /// The field's haptics, resolved once in `init`: a drag is a hot loop.
  private let fieldHaptic: @MainActor @Sendable (FieldHapticEvent) -> Void
  private var texture: ResonanceTouchHaptics
  /// What the renderer's last frame left under the finger, for the haptics.
  private var published: ResonanceFieldProbe?
  private var pending: [Pending] = []
  /// Where the last wake sample was taken, and when (`drag.lx/ly/t` in the design).
  private var comb: (point: CGPoint, time: Double)?
  /// How far the finger has travelled between wake samples (the design's `drag.moved`).
  private var dragDistance = 0.0
  /// Wakes a field that has settled (Reduce Motion stops its display link):
  /// the finger is still followed.
  var wake: (() -> Void)?

  init() {
    @Dependency(\.haptics) var haptics
    fieldHaptic = haptics.field
    texture = ResonanceTouchHaptics(
      crossGap: ResonanceTunables.crossGap.value,
      textureSpeed: ResonanceTunables.textureSpeed.value
    )
  }

  /// The field is on screen: wake the haptics now, since waking them on the
  /// first touch drops that touch's frames.
  func prepare() {
    fieldHaptic(.prepare)
  }

  func touchBegan(at point: CGPoint) {
    let time = CACurrentMediaTime()
    isDown = true
    finger = point
    pressTarget = 1
    comb = (point, time)
    dragDistance = 0
    wake?()
    play(texture.began(at: point, time: time, probe: probe(at: point)))
    guard !MotionReduce.isEnabled else { return }
    pending.append(.ripple(point, amplitude: 0.5))
  }

  func touchMoved(to point: CGPoint) {
    guard isDown else { return }
    let time = CACurrentMediaTime()
    finger = point
    wake?()
    play(texture.moved(to: point, time: time, probe: probe(at: point)))
    guard !MotionReduce.isEnabled, let last = comb else { return }
    let dx = Double(point.x - last.point.x)
    let dy = Double(point.y - last.point.y)
    let distance = (dx * dx + dy * dy).squareRoot()
    guard distance >= 11 else { return }
    let speed = distance / max(time - last.time, 1.0 / 240)
    pending.append(.comb(
      CGPoint(x: (point.x + last.point.x) / 2, y: (point.y + last.point.y) / 2),
      angle: atan2(dy, dx),
      strength: min(max(speed / 420, 0.5), 1)
    ))
    dragDistance += distance
    comb = (point, time)
  }

  func touchEnded() {
    guard isDown else { return }
    let time = CACurrentMediaTime()
    isDown = false
    pressTarget = 0
    comb = nil
    wake?()
    play(texture.ended(time: time))
    guard !MotionReduce.isEnabled else { return }
    pending.append(.ripple(finger, amplitude: dragDistance > 20 ? 1 : 0.75))
  }

  /// The renderer publishes its frame, so the next touch can feel where the
  /// field's waves are under the finger.
  func publish(_ probe: ResonanceFieldProbe) {
    published = probe
  }

  /// The touches since the last frame, for the renderer to stamp with its clock.
  func drain() -> [Pending] {
    defer { pending.removeAll() }
    return pending
  }

  private func probe(at point: CGPoint) -> ResonanceTouchHaptics.Probe {
    published?.probe(at: point) ?? ResonanceTouchHaptics.Probe(strength: 0, crest: 0)
  }

  private func play(_ events: [FieldHapticEvent]) {
    for event in events { fieldHaptic(event) }
  }
}

/// The field's feel under a finger, as a pure value the input owns: a soft
/// landing, a texture that follows the drag, a fine grain for every wave crest
/// it crosses, and a release when it lifts.
nonisolated struct ResonanceTouchHaptics {
  /// What the field was doing under the finger on the last frame.
  struct Probe {
    /// 0 … 1: how lit the needles are there.
    var strength: Double
    /// Which of the mark's waves is under the finger.
    var crest: Int
  }

  /// The least time between two crest grains (s).
  private let crossGap: Double
  private var lastPoint: CGPoint?
  private var lastTime: Double = 0
  private var path: Double = 0
  private var crest: Int?
  private var lastCrossed: Double = -.infinity

  /// `textureSpeed` is the speed where the haptics client's texture is full;
  /// the client maps it, so the drag's speed is reported raw (pt/s).
  init(crossGap: Double, textureSpeed: Double) {
    self.crossGap = crossGap
  }

  mutating func began(at point: CGPoint, time: Double, probe: Probe) -> [FieldHapticEvent] {
    lastPoint = point
    lastTime = time
    path = 0
    crest = probe.crest
    lastCrossed = -.infinity
    return [.touchDown(strength: probe.strength)]
  }

  mutating func moved(to point: CGPoint, time: Double, probe: Probe) -> [FieldHapticEvent] {
    guard let lastPoint else { return [] }
    var events: [FieldHapticEvent] = []
    let dx = Double(point.x - lastPoint.x)
    let dy = Double(point.y - lastPoint.y)
    let distance = (dx * dx + dy * dy).squareRoot()
    path += distance
    let elapsed = max(time - lastTime, 1.0 / 240)
    events.append(.drag(speed: distance / elapsed, strength: probe.strength))
    if crest != probe.crest, time - lastCrossed >= crossGap {
      events.append(.crossed(strength: probe.strength))
      lastCrossed = time
    }
    crest = probe.crest
    self.lastPoint = point
    lastTime = time
    return events
  }

  mutating func ended(time: Double) -> [FieldHapticEvent] {
    guard lastPoint != nil else { return [] }
    lastPoint = nil
    crest = nil
    return [.lift(moved: path > 20)]
  }
}

/// What the renderer's last frame left under a finger, in the field's points:
/// the mark, its source, the wave's phase and where the field is allowed. The
/// probe's strength and crest use the shader's own math, so the feel follows
/// the picture.
nonisolated struct ResonanceFieldProbe: Equatable, Sendable {
  var mark: CGPoint
  /// The source's half extents: the mark's own, or the viewfinder's.
  var halfExtent: CGSize
  /// The lattice pitch (pt): one wave every ten of them.
  var pitch: Double
  /// The mark's wave phase (radians).
  var phase: Double
  var radius: Double
  var top: Double
  var bottom: Double

  func probe(at point: CGPoint) -> ResonanceTouchHaptics.Probe {
    let x = Double(point.x - mark.x)
    let y = Double(point.y - mark.y)
    let distance = shell(SIMD2<Double>(x, y))
    let turns = (2 * .pi / (10 * max(pitch, 0.01)) * distance - phase) / (2 * .pi)
    let crest = turns.isFinite ? Int(turns.rounded(.down)) : 0
    let r = (x * x + y * y).squareRoot()
    let edge = smoothstep(0.4 * max(radius, 0.01), max(radius, 0.01), r)
    var strength = min(max((1 / (1 + max(distance, 0) / 230)) * (1 - edge), 0), 1)
    if point.y < top || point.y > bottom { strength = 0 }
    return ResonanceTouchHaptics.Probe(strength: strength, crest: crest)
  }

  /// Distance from the source in points: the shells are superellipses close in
  /// that hug the source and relax into circles far out (`shell()` in `field.wgsl`).
  private func shell(_ q: SIMD2<Double>) -> Double {
    let b = SIMD2<Double>(Double(halfExtent.width), Double(halfExtent.height))
    guard b.x > 0, b.y > 0 else { return (q.x * q.x + q.y * q.y).squareRoot() }
    let a = SIMD2<Double>(abs(q.x) / b.x, abs(q.y) / b.y)
    let a3 = a * a * a
    let superellipse = (pow(a3.x + a3.y, 1.0 / 3) - 1) * min(b.x, b.y)
    let circle = (q.x * q.x + q.y * q.y).squareRoot() - 0.54 * (b.x + b.y)
    return superellipse + (circle - superellipse) * smoothstep(-14, 40, circle)
  }

  private func smoothstep(_ edge0: Double, _ edge1: Double, _ value: Double) -> Double {
    let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
  }
}

/// One cell of the field's lattice, as `resonanceCells` writes it and
/// `resonanceFragment` reads it: two `vec4f` (32 bytes).
nonisolated struct ResonanceCell: Equatable, Sendable {
  var needle: SIMD4<Float>    // direction x, y, half length (pt), radius (pt)
  var light: SIMD4<Float>     // alpha, energy, warm, unused
}

/// Springs the field's channels toward the scene and draws it: `resonanceCells`
/// lights the lattice on the GPU, then `resonanceFragment` rasterises it.
final class ResonanceFieldRenderer: NSObject, MTKViewDelegate, DotScopeMetalRenderer {
  private struct Uniforms {
    var res: SIMD4<Float>       // w, h (px), k (px per pt), time (s)
    var mark: SIMD4<Float>      // mark x, y, mu, dark
    var st: SIMD4<Float>        // weights: idle, pairing, connected, error
    var ev: SIMD4<Float>        // seconds since pairing, connected and error began; w = progress
    var ph: SIMD4<Float>        // phases: mark wave, computer wave, breath; w = lock
    var sb: SIMD4<Float>        // source half extents (pt), lattice pitch (pt), mark visibility
    var pb: SIMD4<Float>        // computer xy (pt), overlay amount, computer presence
    var mask: SIMD4<Float>      // field radius, top edge, bottom edge (pt)
    var touch: SIMD4<Float>     // finger xy (pt), press, viewfinder half extent (pt, 0 when there is none)
    var grid: SIMD4<Float>      // columns, rows, origin x, y in cells
    var look: SIMD4<Float>      // high contrast (0/1)
    var rip: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    var tp: (
      SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
      SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
      SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )
  }

  /// A ripple left where the finger touched down or let go.
  private struct Ripple {
    var point: CGPoint
    var time: Double
    var amplitude: Double
  }

  /// One wake sample: where the finger was, and which way it was heading.
  private struct Wake {
    var point: CGPoint
    var cos: Double
    var sin: Double
    var time: Double
    var weight: Double
  }

  let shared: DotScopeMetalShared
  var device: MTLDevice { shared.device }
  var isDark = true
  var isStill = false
  var scene: ResonanceFieldScene?
  var input: ResonanceFieldInput?

  /// The design's mark module (`MU`) and the lattice pitch it registers, `MU / 3`.
  private static let mu = Double(ResonanceGeometry.markUnit)
  private static let pitch = ResonanceFieldRenderer.mu / 3
  private static let tau = 2 * Double.pi

  private let kernel: MTLComputePipelineState

  /// The scene's state whose weight is 1, and when each state began.
  private var state = ResonanceFieldState.idle
  private var enter: (pairing: Double, connected: Double, error: Double) = (-1000, -1000, -1000)
  /// The four state weights: idle, pairing, connected, error.
  private var weights = [FieldSpring(1), FieldSpring(0), FieldSpring(0), FieldSpring(0)]
  /// The mark on the design's landing page (195, 262).
  private var mkX = FieldSpring(195)
  private var mkY = FieldSpring(262)
  private var vis = FieldSpring(0)
  private var bx = FieldSpring(2 * ResonanceFieldRenderer.mu)
  private var by = FieldSpring(2.5 * ResonanceFieldRenderer.mu)
  private var over = FieldSpring(0)
  /// The field's radius, top edge and bottom edge (pt); the radius opens from 70.
  private var mask = [FieldSpring(70), FieldSpring(58), FieldSpring(492)]
  private var other = FieldSpring(0)
  private var fin = FieldSpring(0)
  private var prog = FieldSpring(0)
  private var press = FieldSpring(0)
  private var theme = FieldSpring(1)
  /// The waves' direction: a live camera feed runs them inward.
  private var dir = 1.0
  /// The scene's pairing progress, and when it last changed.
  private var progress = 0.0
  private var progressChanged = 0.0
  private var markPhase = 0.0
  private var computerPhase = 0.0
  private var breathPhase = 0.0
  /// Where the finger is; the design rests it at (195, 400).
  private var finger = CGPoint(x: 195, y: 400)
  private var ripples: [Ripple] = []
  private var wake: [Wake] = []
  private var clock = 0.0
  private var hasStarted = false
  private var lastFrame: CFTimeInterval?
  /// One cell per lattice point, remade only when the lattice changes.
  private var columns = 0
  private var rows = 0
  private var cells: MTLBuffer?
#if DEBUG
  /// `OPENCODE_LAB_FIELD_TIME`: run a still this many seconds forward from the
  /// design's initial state, then hold it.
  private static let labSeconds: Double? = {
    guard let text = ProcessInfo.processInfo.environment["OPENCODE_LAB_FIELD_TIME"],
          let seconds = Double(text),
          seconds.isFinite,
          seconds >= 0
    else { return nil }
    return seconds
  }()
  private var labScene: ResonanceFieldScene?
#endif

  /// Reduce Motion stops time; a field whose springs have settled and whose
  /// finger is up draws only when the scene changes. Without it the field
  /// breathes and never settles. A lab still is held.
  var isSettled: Bool {
#if DEBUG
    if Self.labSeconds != nil { return true }
#endif
    guard hasStarted, MotionReduce.isEnabled, input?.isDown != true else { return false }
    return weights.allSatisfy(\.isAtRest)
      && mask.allSatisfy(\.isAtRest)
      && mkX.isAtRest && mkY.isAtRest && vis.isAtRest && bx.isAtRest && by.isAtRest
      && over.isAtRest && other.isAtRest && fin.isAtRest && prog.isAtRest && press.isAtRest
      && theme.isAtRest
  }

  nonisolated private static let pipeline = DotScopeMetalShared.make(fragment: "resonanceFragment")
  nonisolated private static let kernel = DotScopeMetalShared.makeCompute(kernel: "resonanceCells")

  static func make() -> ResonanceFieldRenderer? {
    guard let pipeline, let kernel else { return nil }
    return ResonanceFieldRenderer(pipeline, kernel: kernel.pipeline)
  }

  private init(_ shared: DotScopeMetalShared, kernel: MTLComputePipelineState) {
    self.shared = shared
    self.kernel = kernel
    super.init()
  }

  func resetClock() { lastFrame = nil }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    if isStill { view.setNeedsDisplay() }
  }

  func draw(in view: MTKView) {
    guard let scene else { return }
    if input?.wake == nil { input?.wake = { [weak view] in (view as? DotScopeMTKView)?.isSettled = false } }
    let scale = Double(view.contentScaleFactor)
    let pixels = view.drawableSize
    let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
    guard scale > 0, size.width > 1, size.height > 1 else { return }
    let columns = Int((Double(size.width) / Self.pitch).rounded(.up)) + 2
    let rows = Int((Double(size.height) / Self.pitch).rounded(.up)) + 2
    guard let cells = prepare(columns: columns, rows: rows), let commands = shared.queue.makeCommandBuffer() else { return }

    let calm = MotionReduce.isEnabled ? 0.0 : 1.0
    let now = CACurrentMediaTime()
#if DEBUG
    if let seconds = Self.labSeconds {
      if scene != labScene {
        hold(seconds: seconds, scene: scene)
        labScene = scene
      }
    } else {
      advance(scene: scene, calm: calm, now: now)
    }
#else
    advance(scene: scene, calm: calm, now: now)
#endif
    publishProbe()

    var uniforms = uniforms(
      scene: scene, pixels: pixels, scale: scale, calm: calm, columns: columns, rows: rows
    )
    if let encoder = commands.makeComputeCommandEncoder() {
      encoder.setComputePipelineState(kernel)
      encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.setBuffer(cells, offset: 0, index: 1)
      let width = kernel.threadExecutionWidth
      let height = max(1, min(8, kernel.maxTotalThreadsPerThreadgroup / width))
      encoder.dispatchThreadgroups(
        MTLSize(width: (columns + width - 1) / width, height: (rows + height - 1) / height, depth: 1),
        threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1)
      )
      encoder.endEncoding()
    }
    shared.encodeTriangle(in: view, commands: commands, uniforms: uniforms, buffer: cells)
  }

  /// Applies the scene and steps the simulation by the frame's time.
  private func advance(scene: ResonanceFieldScene, calm: Double, now: CFTimeInterval) {
    apply(scene)
    if let input {
      finger = input.finger
      press.target = input.pressTarget
    }
    drainTouches()
    guard hasStarted else {
      hasStarted = true
      lastFrame = now
      // The phone's appearance, not the design's dark first paint.
      theme.value = theme.target
      theme.velocity = 0
      return
    }
    let dt = AnimationTimeScale.shared.scaledDelta(min(0.05, now - (lastFrame ?? now)))
    lastFrame = now
    clock += dt
    update(dt: dt, calm: calm)
  }

#if DEBUG
  /// A lab still: the whole simulation from its initial state, run `seconds`
  /// of 60 Hz frames, then held (`diag.step(T)` in the design).
  private func hold(seconds: Double, scene: ResonanceFieldScene) {
    reset()
    apply(scene)
    for _ in 0..<Int((seconds * 60).rounded()) {
      clock += 1 / 60
      update(dt: 1 / 60, calm: 1)
    }
  }

  /// The design's constructor: the mark on the landing page, the field opening
  /// outward from a 70 pt radius, idle.
  private func reset() {
    state = .idle
    enter = (-1000, -1000, -1000)
    weights = [FieldSpring(1), FieldSpring(0), FieldSpring(0), FieldSpring(0)]
    mkX = FieldSpring(195)
    mkY = FieldSpring(262)
    vis = FieldSpring(0)
    bx = FieldSpring(2 * Self.mu)
    by = FieldSpring(2.5 * Self.mu)
    over = FieldSpring(0)
    mask = [FieldSpring(70), FieldSpring(58), FieldSpring(492)]
    other = FieldSpring(0)
    fin = FieldSpring(0)
    prog = FieldSpring(0)
    press = FieldSpring(0)
    theme = FieldSpring(isDark ? 1 : 0)
    dir = 1
    progress = 0
    progressChanged = 0
    markPhase = 0
    computerPhase = 0
    breathPhase = 0
    finger = CGPoint(x: 195, y: 400)
    ripples.removeAll()
    wake.removeAll()
    clock = 0
    lastFrame = nil
  }
#endif

  /// Points every channel at what the scene needs. Each is a spring target, so
  /// a change mid-flight keeps the position and velocity it has (`apply()`).
  private func apply(_ scene: ResonanceFieldScene) {
    mkX.target = Double(scene.mark.x)
    mkY.target = Double(scene.mark.y)
    mask[0].target = Double(scene.radius)
    mask[1].target = Double(scene.maskTop)
    mask[2].target = Double(scene.maskBottom)
    let live = scene.isLive
    vis.target = live ? 0 : 1
    over.target = live ? 1 : 0
    bx.target = live ? 56 : 2 * Self.mu
    by.target = live ? 56 : 2.5 * Self.mu
    fin.target = live ? 124 : 0
    dir = live ? -1 : 1
    other.target = scene.showsComputer ? 1 : 0
    theme.target = isDark ? 1 : 0
    setState(scene.state)
    setProgress(scene.progress)
  }

  private func setState(_ next: ResonanceFieldState) {
    guard next != state else { return }
    state = next
    for index in weights.indices {
      weights[index].target = ResonanceFieldState(rawValue: index) == next ? 1 : 0
    }
    switch next {
    case .idle: break
    case .pairing: enter.pairing = clock
    case .connected: enter.connected = clock
    case .error: enter.error = clock
    }
  }

  private func setProgress(_ next: Double) {
    guard next != progress else { return }
    progress = next
    progressChanged = clock
  }

  private func update(dt: Double, calm: Double) {
    for index in weights.indices { weights[index].step(dt, ResonanceTunables.blend) }
    press.step(dt, ResonanceTunables.press)
    other.step(dt, ResonanceTunables.glide)
    fin.step(dt, ResonanceTunables.glide)
    prog.target = progressTarget
    prog.step(dt, ResonanceTunables.lock)
    mkX.step(dt, ResonanceTunables.glide)
    mkY.step(dt, ResonanceTunables.glide)
    vis.step(dt, ResonanceTunables.glide)
    bx.step(dt, ResonanceTunables.glide)
    by.step(dt, ResonanceTunables.glide)
    over.step(dt, ResonanceTunables.glide)
    for index in mask.indices { mask[index].step(dt, ResonanceTunables.glide) }
    theme.step(dt, ResonanceTunables.glide)

    let wi = max(weights[0].value, 0)
    let wp = max(weights[1].value, 0)
    let p = min(max(prog.value, 0), 1)
    let lock = p * p * (3 - 2 * p)
    // Both sources run at their own rate until the computer's is pulled onto
    // the mark's: frequency first, then phase.
    let omega = (1.25 * wi + 3.3 * wp + 0.2) * dir * calm
    markPhase = (markPhase + omega * dt).truncatingRemainder(dividingBy: Self.tau * 100)
    computerPhase += omega * (1 + 0.26 * (1 - lock)) * dt
    var gap = (markPhase - computerPhase).truncatingRemainder(dividingBy: Self.tau)
    if gap > .pi { gap -= Self.tau } else if gap < -.pi { gap += Self.tau }
    computerPhase += gap * min(1, 4 * lock * lock * dt)
    breathPhase = (breathPhase + 1.05 * calm * dt).truncatingRemainder(dividingBy: Self.tau)

    ripples.removeAll { clock - $0.time >= 4.5 }
    wake.removeAll { clock - $0.time >= 5 }
  }

  /// While pairing waits, the lock creeps toward its next step so the field
  /// never sits still between them.
  private var progressTarget: Double {
    guard progress > 0, progress < 1 else { return progress }
    let creep = ResonanceTunables.progressCreep.value * (1 - exp(-(clock - progressChanged) / 2.5))
    return min(1, progress + creep)
  }

  /// The touches since the last frame, stamped with the field's clock.
  private func drainTouches() {
    guard let input else { return }
    for event in input.drain() {
      switch event {
      case let .ripple(point, amplitude):
        ripples.append(Ripple(point: point, time: clock, amplitude: amplitude))
        if ripples.count > 4 { ripples.removeFirst(ripples.count - 4) }
      case let .comb(point, angle, strength):
        wake.append(Wake(point: point, cos: cos(2 * angle), sin: sin(2 * angle), time: clock, weight: strength))
        if wake.count > 24 { wake.removeFirst(wake.count - 24) }
      }
    }
  }

  /// One cell per lattice point, shared memory, remade only when the lattice changes.
  private func prepare(columns: Int, rows: Int) -> MTLBuffer? {
    if columns == self.columns, rows == self.rows, let cells { return cells }
    let count = max(1, columns * rows)
    guard let buffer = shared.device.makeBuffer(
      length: count * MemoryLayout<ResonanceCell>.stride, options: .storageModeShared
    ) else {
      self.columns = 0
      self.rows = 0
      cells = nil
      return nil
    }
    memset(buffer.contents(), 0, buffer.length)
    cells = buffer
    self.columns = columns
    self.rows = rows
    return buffer
  }

  /// What the last frame left under the finger, for the touch channel's haptics.
  private func publishProbe() {
    input?.publish(ResonanceFieldProbe(
      mark: CGPoint(x: mkX.value, y: mkY.value),
      halfExtent: CGSize(width: bx.value, height: by.value),
      pitch: Self.pitch,
      phase: markPhase,
      radius: mask[0].value,
      top: mask[1].value,
      bottom: mask[2].value
    ))
  }

  private func uniforms(
    scene: ResonanceFieldScene, pixels: CGSize, scale: Double, calm: Double, columns: Int, rows: Int
  ) -> Uniforms {
    let p = min(max(prog.value, 0), 1)
    let lock = p * p * (3 - 2 * p)
    var uniforms = Uniforms(
      res: [Float(pixels.width), Float(pixels.height), Float(scale), Float(clock * calm)],
      mark: [
        Float(mkX.value), Float(mkY.value), Float(Self.mu), Float(min(max(theme.value, 0), 1)),
      ],
      st: [Float(weights[0].value), Float(weights[1].value), Float(weights[2].value), Float(weights[3].value)],
      ev: [
        Float(min(clock - enter.pairing, 1000)),
        Float(min(clock - enter.connected, 1000)),
        Float(min(clock - enter.error, 1000)),
        Float(p),
      ],
      ph: [
        Float(markPhase),
        Float(computerPhase.truncatingRemainder(dividingBy: Self.tau * 100)),
        Float(breathPhase),
        Float(lock),
      ],
      sb: [Float(bx.value), Float(by.value), Float(Self.pitch), Float(min(max(vis.value, 0), 1))],
      pb: [
        Float(mkX.value + 176),
        Float(mkY.value - 396),
        Float(min(max(over.value, 0), 1)),
        Float(min(max(other.value, 0), 1)),
      ],
      mask: [
        Float(mask[0].value), Float(mask[1].value), Float(mask[2].value), 0,
      ],
      touch: [Float(finger.x), Float(finger.y), Float(max(press.value, 0)), Float(max(fin.value, 0))],
      grid: [
        Float(columns),
        Float(rows),
        Float((mkX.value / Self.pitch).rounded(.down) + 1),
        Float((mkY.value / Self.pitch).rounded(.down) + 1),
      ],
      look: [scene.highContrast ? 1 : 0, 0, 0, 0],
      rip: (.zero, .zero, .zero, .zero),
      tp: (
        .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero,
        .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero,
        .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero
      )
    )
    withUnsafeMutableBytes(of: &uniforms.rip) { bytes in
      let samples = bytes.bindMemory(to: SIMD4<Float>.self)
      for index in samples.indices {
        guard index < ripples.count else { samples[index] = .zero; continue }
        let ripple = ripples[index]
        samples[index] = [
          Float(ripple.point.x), Float(ripple.point.y), Float(clock - ripple.time), Float(ripple.amplitude),
        ]
      }
    }
    withUnsafeMutableBytes(of: &uniforms.tp) { bytes in
      let samples = bytes.bindMemory(to: SIMD4<Float>.self)
      for index in samples.indices {
        guard index < wake.count else { samples[index] = .zero; continue }
        let sample = wake[index]
        let age = clock - sample.time
        let weight = sample.weight * min(1, age / 0.08) * exp(-age / 1.1)
        samples[index] = [
          Float(sample.point.x), Float(sample.point.y), Float(sample.cos * weight), Float(sample.sin * weight),
        ]
      }
    }
    return uniforms
  }
}
