import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

@MainActor
@Suite(.serialized)
struct ComposerTextKit2AndHandbackTests {
  private static let skillChip = ComposerAutocompleteChip(
    id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
    item: .skill(OpenCodeAutocompleteSkill(id: "kit-motion", name: "kit-motion", description: "Motion"))
  )

  private static let commandChip = ComposerAutocompleteChip(
    id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
    item: .command(OpenCodeAutocompleteCommand(name: "review", description: "Review"))
  )

  private static let sessionChip = ComposerAutocompleteChip(
    id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
    item: .session(OpenCodeAutocompleteSession(
      id: "ses_0123456789abcdefghijklmnop",
      title: "Fix iPad-pro crash loop",
      project: "opencode-ios",
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    ))
  )

  private static let longSessionChip = ComposerAutocompleteChip(
    id: UUID(uuidString: "00000000-0000-0000-0000-000000000104")!,
    item: .session(OpenCodeAutocompleteSession(
      id: "ses_9876543210abcdefghijklmnop",
      title: "Investigate why very long session titles in composer autocomplete stay atomic on one line",
      project: "opencode-ios",
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    ))
  )

  @Test
  func attachingBridgeSyncingAndMeasuringChipsNeverDowngradesTextKit2() throws {
    let hosted = try TestWindowHost(Color.clear)
    defer {
      hosted.window.rootViewController = nil
      hosted.close()
    }

    let view = ImagePasteTextView(frame: .zero)
    view.textContainer.lineFragmentPadding = 0
    hosted.host.view.addSubview(view)
    defer { view.removeFromSuperview() }

    #expect(view.textLayoutManager != nil, "ImagePasteTextView starts on TextKit 2")

    var draft = ""
    let bridge = ComposerAutocompleteTextBridge()
    bridge.isEnabled = true

    let input = ComposerTextInput(
      text: .init(get: { draft }, set: { draft = $0 }),
      currentText: { draft },
      isFocused: .constant(false),
      expanded: true,
      onImagePaste: { _ in },
      autocompleteBridge: bridge
    )
    let coordinator = input.makeCoordinator()
    view.delegate = coordinator

    // 1. Initial empty-draft sync and first-frame `sizeThatFits` (iPad launch path).
    input.configure(view, coordinator: coordinator)
    #expect(view.textLayoutManager != nil)
    #expect(view.textLayoutManager?.delegate === bridge)

    let emptyMeasured = input.measureSize(width: 680, uiView: view)
    #expect(emptyMeasured.height > 0)
    #expect(view.textLayoutManager != nil, "First-frame measurement never downgrades TextKit 2")

    // 2. Active `@` trigger styling.
    draft = "@kit"
    bridge.isOpen = true
    bridge.activeTrigger = AutocompleteTrigger(
      mode: .mention, query: "kit", key: "at:0", utf16Start: 0, utf16End: 4
    )
    _ = input.measureSize(width: 680, uiView: view)
    input.configure(view, coordinator: coordinator)
    #expect(view.textLayoutManager != nil)

    // 3. Multi-chip sync, measurement, layoutSubviews, and window-slot lookup.
    draft = "Check @kit-motion and @Fix iPad-pro crash loop now"
    bridge.isOpen = false
    bridge.activeTrigger = nil
    bridge.chips = [Self.skillChip, Self.sessionChip]
    let chipMeasured = input.measureSize(width: 320, uiView: view)
    view.frame = CGRect(x: 16, y: 40, width: 320, height: chipMeasured.height)
    input.configure(view, coordinator: coordinator)
    view.setNeedsLayout()
    view.layoutIfNeeded()

    #expect(view.textLayoutManager != nil, "Chip styling and layout keep TextKit 2 active")
    #expect(view.textLayoutManager?.delegate === bridge)
    #expect(bridge.chipSlotInWindow(chipID: Self.skillChip.id) != nil)
    #expect(bridge.chipSlotInWindow(chipID: Self.sessionChip.id) != nil)
    #expect(view.textLayoutManager != nil, "chipSlotInWindow never downgrades TextKit 2")
  }

  @Test
  func inlineChipsWrapWholeAndComputeAccurateChipFramesAndWindowSlots() throws {
    let hosted = try TestWindowHost(Color.clear)
    defer {
      hosted.window.rootViewController = nil
      hosted.close()
    }

    let view = ImagePasteTextView(frame: CGRect(x: 20, y: 80, width: 320, height: 120))
    view.font = .systemFont(ofSize: 16)
    view.textContainer.lineFragmentPadding = 0
    view.textContainerInset = UIEdgeInsets(top: 16, left: 0, bottom: 0, right: 0)
    hosted.host.view.addSubview(view)
    defer { view.removeFromSuperview() }

    let bridge = ComposerAutocompleteTextBridge()
    bridge.isEnabled = true

    // 1. Two chips side-by-side on one wide line.
    view.text = "@kit-motion /review"
    bridge.chips = [Self.skillChip, Self.commandChip]
    bridge.sync(in: view)
    view.layoutIfNeeded()

    let chipSubviews = view.subviews.compactMap { $0 as? AutocompleteChipView }
    #expect(chipSubviews.count == 2)
    let skillView = try #require(chipSubviews.first { $0.chipID == Self.skillChip.id })
    let commandView = try #require(chipSubviews.first { $0.chipID == Self.commandChip.id })
    #expect(!skillView.isHidden && !skillView.frame.isEmpty)
    #expect(!commandView.isHidden && !commandView.frame.isEmpty)
    #expect(commandView.frame.minX >= skillView.frame.maxX, "Second chip sits after the first chip's reserved width")
    #expect(abs(skillView.frame.minY - commandView.frame.minY) <= 1, "Both chips share the same line")

    let skillSlot = try #require(bridge.chipSlotInWindow(chipID: Self.skillChip.id))
    let expectedSkillWindow = view.convert(skillView.frame, to: nil)
    #expect(abs(skillSlot.minX - expectedSkillWindow.minX) <= 0.01)
    #expect(abs(skillSlot.minY - expectedSkillWindow.minY) <= 0.01)
    #expect(abs(skillSlot.width - expectedSkillWindow.width) <= 0.01)
    #expect(abs(skillSlot.height - expectedSkillWindow.height) <= 0.01)

    // 2. Multi-word hyphenated session chip after an emoji wraps whole onto a single line,
    // and prepending text before an existing chip updates chipSlotInWindow accurately.
    view.frame = CGRect(x: 20, y: 80, width: 220, height: 140)
    view.text = "@Fix iPad-pro crash loop suffix"
    bridge.chips = [Self.sessionChip]
    bridge.sync(in: view)
    let initialSlot = try #require(bridge.chipSlotInWindow(chipID: Self.sessionChip.id))

    view.text = "🚀 Prefix words @Fix iPad-pro crash loop suffix"
    let shiftedSlot = try #require(bridge.chipSlotInWindow(chipID: Self.sessionChip.id))
    #expect(shiftedSlot.minY > initialSlot.minY + 8, "Prepending text before an existing chip updates its TextKit 2 slot")
    bridge.sync(in: view)
    view.layoutIfNeeded()

    let tlm = try #require(view.textLayoutManager)
    let lineStrings = Self.renderedLines(in: tlm)
    #expect(lineStrings.count >= 3, "Prefix, atomic session chip, and suffix occupy separate lines: \(lineStrings)")
    #expect(lineStrings.contains { $0.contains("@Fix iPad-pro crash loop") }, "Session chip token stays unbroken on one line: \(lineStrings)")

    let nsText = view.text as NSString
    let chipRange = nsText.range(of: "@Fix iPad-pro crash loop")
    let fgColor = view.textStorage.attribute(.foregroundColor, at: chipRange.location, effectiveRange: nil) as? UIColor
    #expect(fgColor == UIColor.clear, "Underlying chip token text ink is hidden")

    let sessionChipView = try #require(view.subviews.compactMap { $0 as? AutocompleteChipView }.first)
    let expectedWidth = AutocompleteChipMetrics.width(
      for: Self.sessionChip.item.title,
      maxWidth: 220,
      traitCollection: view.traitCollection
    )
    #expect(abs(sessionChipView.frame.width - expectedWidth) <= 1)
    #expect(sessionChipView.frame.minY > view.textContainerInset.top + 8, "Wrapped chip view sits on the second line")

    // 3. Very long session title scales down without shrinking line height or wrapping mid-token.
    let baseLineHeight = ImagePasteTextView.lineHeight(of: view.font!)
    view.text = Self.longSessionChip.token + " tail"
    bridge.chips = [Self.longSessionChip]
    bridge.sync(in: view)
    let longLines = Self.renderedLineBounds(in: tlm)
    #expect(longLines.count == 2, "Long session chip stays on line 0 and tail wraps to line 1")
    if let firstLine = longLines.first {
      #expect(firstLine.bounds.height >= baseLineHeight - 2, "Leading baseFont character preserves full line height")
    }

    // 4. Clearing chips removes all chip subviews and stays on TextKit 2.
    bridge.chips = []
    bridge.sync(in: view)
    #expect(view.subviews.compactMap { $0 as? AutocompleteChipView }.isEmpty)
    #expect(view.textLayoutManager != nil)
  }

  @Test
  func handbackEliminatesReEntrantExclusivityConflictDuringBecomeFirstResponder() throws {
    let hosted = try TestWindowHost(Color.clear)
    defer {
      hosted.window.rootViewController = nil
      hosted.close()
    }

    // 1. Re-entrant delegate callback while caller holds exclusive write access on handback state.
    let owner = HandbackStateOwner()
    let bridge = ComposerAutocompleteTextBridge()
    bridge.isEnabled = true
    bridge.chips = [Self.skillChip]

    let view = ImagePasteTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
    view.textContainer.lineFragmentPadding = 0
    let input = ComposerTextInput(
      text: .init(get: { owner.state.draft }, set: { owner.state.draft = $0 }),
      currentText: { owner.state.draft },
      isFocused: .init(get: { owner.state.isFocused }, set: { owner.state.isFocused = $0 }),
      expanded: true,
      onImagePaste: { _ in },
      autocompleteBridge: bridge
    )
    let coordinator = input.makeCoordinator()
    view.delegate = coordinator
    hosted.host.view.addSubview(view)
    defer {
      view.resignFirstResponder()
      view.removeFromSuperview()
    }
    input.configure(view, coordinator: coordinator)

    let outcome = owner.state.handback(to: view)
    #expect(outcome == .raised)
    #expect(view.isFirstResponder)
    #expect(owner.state.isFocused)
    #expect(!MessageFieldFocusHandback.isHandingBack(view))
    #expect(view.textLayoutManager != nil)

    // Normal user responder transitions outside `attempt` still update `isFocused`.
    #expect(view.resignFirstResponder())
    #expect(!owner.state.isFocused)
    #expect(view.becomeFirstResponder())
    #expect(owner.state.isFocused)
    _ = view.resignFirstResponder()

    // 2. Direct recursive re-entry into `MessageFieldFocusHandback.attempt` inside `textViewDidBeginEditing`.
    let reentrantField = UITextView(frame: CGRect(x: 0, y: 70, width: 240, height: 40))
    let reentrantDelegate = ReentrantHandbackDelegate()
    reentrantField.delegate = reentrantDelegate
    hosted.host.view.addSubview(reentrantField)
    defer {
      reentrantField.resignFirstResponder()
      reentrantField.removeFromSuperview()
    }
    #expect(MessageFieldFocusHandback.attempt(reentrantField, sessionSheetDismissing: false) == .raised)
    #expect(reentrantField.isFirstResponder)
    #expect(reentrantDelegate.shouldBeginCount == 1)
    #expect(reentrantDelegate.nestedShouldBeginOutcome == .refused, "In-flight guard blocks recursive becomeFirstResponder")
    #expect(reentrantDelegate.didBeginCount == 1)
    #expect(reentrantDelegate.nestedDidBeginOutcome == .raised)
    _ = reentrantField.resignFirstResponder()

    // 3. While a modal sheet covers a field (both before and during dismissal), handback refuses/defers instead of raising underneath.
    let scene = try #require(hosted.window.windowScene)
    let sheetWindow = UIWindow(windowScene: scene)
    sheetWindow.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
    let root = StubPresentingRootController()
    let coveredField = UITextView(frame: CGRect(x: 0, y: 0, width: 240, height: 40))
    root.view.addSubview(coveredField)
    sheetWindow.rootViewController = root
    sheetWindow.makeKeyAndVisible()
    defer {
      coveredField.resignFirstResponder()
      sheetWindow.rootViewController = nil
      sheetWindow.isHidden = true
    }

    let sheet = DismissObservingSheetController()
    _ = sheet.view
    root.stubbedPresented = sheet
    #expect(MessageFieldFocusHandback.dismissingSheet(above: coveredField) == nil)
    #expect(MessageFieldFocusHandback.attempt(coveredField, sessionSheetDismissing: false) == .refused)
    #expect(!coveredField.isFirstResponder)

    sheet.simulatedDismissing = true
    #expect(MessageFieldFocusHandback.dismissingSheet(above: coveredField) === sheet)
    #expect(MessageFieldFocusHandback.attempt(coveredField, sessionSheetDismissing: true) == .deferredToSheetDismiss)
    #expect(!coveredField.isFirstResponder)

    root.stubbedPresented = nil
    #expect(MessageFieldFocusHandback.attempt(coveredField, sessionSheetDismissing: false) == .raised)
    #expect(coveredField.isFirstResponder)
  }

  private static func renderedLines(in textLayoutManager: NSTextLayoutManager) -> [String] {
    renderedLineBounds(in: textLayoutManager).map(\.text)
  }

  private static func renderedLineBounds(in textLayoutManager: NSTextLayoutManager) -> [(text: String, bounds: CGRect)] {
    var result: [(String, CGRect)] = []
    textLayoutManager.enumerateTextLayoutFragments(
      from: textLayoutManager.documentRange.location,
      options: [.ensuresLayout]
    ) { fragment in
      for line in fragment.textLineFragments {
        let text = (line.attributedString.string as NSString).substring(with: line.characterRange)
        result.append((text, line.typographicBounds))
      }
      return true
    }
    return result
  }
}

@MainActor
private final class HandbackStateOwner {
  struct State {
    var draft = "@kit-motion "
    var isFocused = false

    /// Holds an exclusive Swift write access on `owner.state` across `attempt`.
    mutating func handback(to field: UIResponder) -> MessageFieldFocusHandback {
      let result = MessageFieldFocusHandback.attempt(field, sessionSheetDismissing: false)
      if result == .raised {
        isFocused = true
      }
      return result
    }
  }

  var state = State()
}

@MainActor
private final class StubPresentingRootController: UIViewController {
  var stubbedPresented: UIViewController?
  override var presentedViewController: UIViewController? { stubbedPresented ?? super.presentedViewController }
}

@MainActor
private final class DismissObservingSheetController: UIViewController {
  var simulatedDismissing = false
  override var isBeingDismissed: Bool { simulatedDismissing || super.isBeingDismissed }
}

@MainActor
private final class ReentrantHandbackDelegate: NSObject, UITextViewDelegate {
  var shouldBeginCount = 0
  var nestedShouldBeginOutcome: MessageFieldFocusHandback?
  var didBeginCount = 0
  var nestedDidBeginOutcome: MessageFieldFocusHandback?

  func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
    shouldBeginCount += 1
    nestedShouldBeginOutcome = MessageFieldFocusHandback.attempt(textView, sessionSheetDismissing: false)
    return true
  }

  func textViewDidBeginEditing(_ textView: UITextView) {
    didBeginCount += 1
    nestedDidBeginOutcome = MessageFieldFocusHandback.attempt(textView, sessionSheetDismissing: false)
  }
}
