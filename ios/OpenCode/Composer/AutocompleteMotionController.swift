import CoreGraphics
import Foundation
import Observation
import QuartzCore
import SwiftUI
import UIKit

/// Drives `AutocompleteSimulation` at 60–120 Hz on a `CADisplayLink` and records
/// per-frame glass traces for `-lab-glass-trace`.
@MainActor
@Observable
final class AutocompleteMotionController {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  private(set) var currentFrame: AutocompleteSimulation.Frame
  @ObservationIgnored private(set) var simulation: AutocompleteSimulation
  private(set) var traceSummary = ""

  @ObservationIgnored private var link: CADisplayLink?
  @ObservationIgnored private var lastTimestamp: CFTimeInterval?
  @ObservationIgnored private var isFrameFlushScheduled = false
  @ObservationIgnored private var deferredFrame: AutocompleteSimulation.Frame?
  @ObservationIgnored var composerWidth: CGFloat = 350
  @ObservationIgnored var composerHeight: CGFloat = 100
  @ObservationIgnored var displayScale: CGFloat = max(UITraitCollection.current.displayScale, 1)
  @ObservationIgnored private var lastChooseGeneration = 0
  @ObservationIgnored var chipSlotProvider: ((UUID) -> CGRect?)?
  @ObservationIgnored var onChipFlightLanded: (() -> Void)?

  // Per-frame glass trace (`-lab-glass-trace`).
  @ObservationIgnored private var tracePhase = ""
  @ObservationIgnored private var traceStartedAt: CFTimeInterval = 0
  @ObservationIgnored private var traceSamples: [(lift: CGFloat, height: CGFloat, ms: Double)] = []
  @ObservationIgnored private var tracePhases: [String] = []

  init() {
    let sim = AutocompleteSimulation()
    let scale = max(UITraitCollection.current.displayScale, 1)
    self.simulation = sim
    self.displayScale = scale
    self.currentFrame = sim.frame(composerWidth: 350, composerHeight: 100, displayScale: scale)
  }

  var isOpen: Bool { currentFrame.isOpen }
  var isShown: Bool { currentFrame.isShown }
  var glassLift: CGFloat { currentFrame.glassLift }
  var glassExtent: CGFloat {
    simulation.params.reducedMotion && currentFrame.isShown
      ? currentFrame.restingLift
      : currentFrame.glassLift
  }

  func isChipHidden(_ id: UUID) -> Bool {
    simulation.flights.contains(where: { $0.chipID == id })
  }

  func updateDisplayScale(_ scale: CGFloat) {
    let clamped = max(scale, 1)
    guard abs(clamped - displayScale) > 0.01 else { return }
    displayScale = clamped
    updateCurrentFrame()
  }

  func sync(
    state: ComposerAutocompleteState,
    composerWidth: CGFloat,
    composerHeight: CGFloat = 100,
    displayScale: CGFloat? = nil,
    reducedMotion: Bool,
    deferFramePublish: Bool = false
  ) {
    if composerWidth > 40 { self.composerWidth = composerWidth }
    if composerHeight > 20 { self.composerHeight = composerHeight }
    if let displayScale, displayScale > 0 {
      self.displayScale = displayScale
    } else {
      self.displayScale = max(UITraitCollection.current.displayScale, 1)
    }
    simulation.params = AutocompleteParameters.current(reducedMotion: reducedMotion)

    let wasOpen = simulation.isOpen
    if state.chooseGeneration != lastChooseGeneration {
      lastChooseGeneration = state.chooseGeneration
      if let chip = state.lastChosenChip {
        let slot = chipSlotProvider?(chip.id) ?? CGRect(x: 19, y: 16, width: AutocompleteChipMetrics.width(for: chip.item.title), height: AutocompleteChipMetrics.height)
        simulation.launchFlight(
          rowID: chip.item.id,
          chip: chip,
          composerWidth: self.composerWidth,
          composerHeight: self.composerHeight,
          displayScale: self.displayScale,
          targetRect: slot
        )
      }
    }

    simulation.sync(
      isOpen: state.isOpen,
      mode: state.activeTrigger?.mode,
      query: state.activeTrigger?.query ?? "",
      key: state.activeTrigger?.key,
      items: state.rows,
      selectedRowID: state.selectedRowID,
      userMoved: state.userMovedSelection,
      composerWidth: self.composerWidth
    )

    let nextFrame = updateCurrentFrame(deferPublish: deferFramePublish)

    reportToXRay(nextFrame)
    if !wasOpen && simulation.isOpen {
      beginTrace("open", frame: nextFrame)
    } else if wasOpen && !simulation.isOpen {
      beginTrace("close", frame: nextFrame)
    } else if !tracePhase.isEmpty {
      recordTraceSample(ms: (simulation.time - traceStartedAt) * 1000, frame: nextFrame)
    }

    if simulation.isAnimating {
      startLinkIfNeeded()
    } else {
      stopLink()
    }
  }

  func reset() {
    stopLink()
    simulation = AutocompleteSimulation()
    updateCurrentFrame()
  }

  func scroll(by deltaY: CGFloat) {
    let listWidth = max(0, composerWidth - 2 * simulation.params.padding)
    simulation.scroll(by: deltaY, listWidth: listWidth)
    let nextFrame = updateCurrentFrame()
    reportToXRay(nextFrame)
  }

  func endScroll() {
    simulation.endScroll()
    startLinkIfNeeded()
  }

  /// Publishes `nextFrame` when it differs from `currentFrame`. When `deferPublish`
  /// is set (such as from `.onChange(of: store.autocomplete)` mid-reducer), the
  /// `@Observable` write is coalesced onto the main runloop right after the
  /// active reducer and `UpdateGroup` unwind, avoiding a synchronous nested
  /// `GraphHost.flushTransactions()` on a phone's 1 MB main-thread stack.
  @discardableResult
  private func updateCurrentFrame(deferPublish: Bool = false) -> AutocompleteSimulation.Frame {
    let nextFrame = simulation.frame(
      composerWidth: composerWidth,
      composerHeight: composerHeight,
      displayScale: displayScale
    )
    let bothInactive = !currentFrame.isOpen && !currentFrame.isShown && currentFrame.flights.isEmpty
      && !nextFrame.isOpen && !nextFrame.isShown && nextFrame.flights.isEmpty
    guard !bothInactive, nextFrame != currentFrame else {
      deferredFrame = nil
      return nextFrame
    }
    if deferPublish {
      deferredFrame = nextFrame
      if !isFrameFlushScheduled {
        isFrameFlushScheduled = true
        let mainLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
          MainActor.assumeIsolated {
            self?.flushDeferredFrame()
          }
        }
        CFRunLoopWakeUp(mainLoop)
      }
      return nextFrame
    }
    deferredFrame = nil
    applyCurrentFrame(nextFrame)
    return nextFrame
  }

  private func flushDeferredFrame() {
    isFrameFlushScheduled = false
    guard let nextFrame = deferredFrame else { return }
    deferredFrame = nil
    guard nextFrame != currentFrame else { return }
    applyCurrentFrame(nextFrame)
  }

  private func applyCurrentFrame(_ nextFrame: AutocompleteSimulation.Frame) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      currentFrame = nextFrame
    }
  }

  private func reportToXRay(_ frame: AutocompleteSimulation.Frame) {
    #if DEBUG
    if MotionXRay.shared.isRecording {
      MotionXRay.shared.recordAutocomplete(frame)
    }
    #endif
  }

  private func startLinkIfNeeded() {
    guard link == nil else { return }
    lastTimestamp = nil
    let displayLink = DisplayLinkTarget.link { [weak self] link in
      guard let self else { return link.invalidate() }
      self.tick(link)
    }
    displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link = displayLink
  }

  private func stopLink() {
    link?.invalidate()
    link = nil
    lastTimestamp = nil
    finishTraceIfNeeded()
  }

  fileprivate func tick(_ link: CADisplayLink) {
    let rawDt: Double
    if let last = lastTimestamp {
      rawDt = min(max(link.timestamp - last, 1.0 / 240.0), 1.0 / 20.0)
    } else {
      rawDt = 1.0 / 60.0
    }
    lastTimestamp = link.timestamp
    let dt = CGFloat(AnimationTimeScale.shared.scaledDelta(rawDt))

    // Keep in-flight chip targets synced with the text view's live layout.
    if let provider = chipSlotProvider {
      for flight in simulation.flights {
        if let rect = provider(flight.chipID) {
          simulation.updateFlightTarget(chipID: flight.chipID, targetRect: rect)
        }
      }
    }

    let previousFlightCount = simulation.flights.count
    simulation.step(dt: dt, composerWidth: composerWidth)
    let nextFrame = updateCurrentFrame()
    reportToXRay(nextFrame)

    if simulation.flights.count < previousFlightCount {
      onChipFlightLanded?()
    }

    if !tracePhase.isEmpty {
      recordTraceSample(ms: (simulation.time - traceStartedAt) * 1000, frame: nextFrame)
      if simulation.g.isStill() && simulation.h.isStill() && traceSamples.count >= 2 {
        publishTraceSnapshot()
      }
    }

    if !simulation.isAnimating {
      stopLink()
    }
  }

  private func beginTrace(_ name: String, frame: AutocompleteSimulation.Frame) {
    finishTraceIfNeeded()
    tracePhase = name
    traceStartedAt = simulation.time
    let lift = frame.glassLift
    traceSamples = [(lift: lift, height: frame.glassRect.height, ms: 0)]
  }

  private func recordTraceSample(ms: Double, frame: AutocompleteSimulation.Frame) {
    guard !tracePhase.isEmpty else { return }
    let lift = frame.glassLift
    let height = frame.glassRect.height
    if let last = traceSamples.last, abs(last.lift - lift) < 0.01, abs(last.height - height) < 0.01 {
      return
    }
    traceSamples.append((lift: lift, height: height, ms: ms))
  }

  private func publishTraceSnapshot() {
    guard !tracePhase.isEmpty, !traceSamples.isEmpty else { return }
    var maxJumpPt: Double = 0
    if let first = traceSamples.first, let last = traceSamples.last, traceSamples.count >= 2 {
      let direction: CGFloat = (last.height - first.height) >= 0 ? 1 : -1
      var prevSpeedPerMs: Double = 0
      var passedPeak = false
      for i in 1..<traceSamples.count {
        let prev = traceSamples[i - 1]
        let curr = traceSamples[i]
        let dh = curr.height - prev.height
        let dtMs = curr.ms - prev.ms
        if dtMs < 0.5 {
          // Instantaneous state sync must never snap the glass height.
          maxJumpPt = max(maxJumpPt, Double(abs(dh)))
          continue
        }
        let signed = dh * direction
        if signed < 0 {
          // Reversal against the phase's travel direction.
          maxJumpPt = max(maxJumpPt, Double(-signed))
        }
        let speedPerMs = Double(max(0, signed)) / max(4.0, dtMs)
        if speedPerMs < prevSpeedPerMs - 0.02 {
          passedPeak = true
        } else if passedPeak, speedPerMs > prevSpeedPerMs {
          // Post-peak speed jump (normalized to one 120 Hz frame).
          maxJumpPt = max(maxJumpPt, (speedPerMs - prevSpeedPerMs) * (1000.0 / 120.0))
        }
        prevSpeedPerMs = speedPerMs
      }
    }
    let encoded = traceSamples.map { s in
      String(format: "%.1f,%.1f@%.1f", s.lift, s.height, s.ms)
    }.joined(separator: " ")
    tracePhases.removeAll { $0.hasPrefix(tracePhase + ":") }
    tracePhases.append(String(format: "%@: maxStep=%.3f %@", tracePhase, maxJumpPt, encoded))
    traceSummary = tracePhases.joined(separator: "|")
  }

  private func finishTraceIfNeeded() {
    guard !tracePhase.isEmpty, !traceSamples.isEmpty else {
      tracePhase = ""
      return
    }
    publishTraceSnapshot()
    tracePhase = ""
  }
}
