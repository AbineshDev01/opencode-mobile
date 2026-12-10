import UIKit

extension ImagePasteTextView {
  /// Maximum UTF-16 length laid out eagerly across the entire document; past
  /// this threshold measurement and scrolling stay O(1) / viewport-bounded (#348).
  static let maxFullLayoutLength = 4_000

  /// Checks whether `candidate == previous + "\n"` at the UTF-8 byte level
  /// without allocating `previous + "\n"` or tripping `\r` + `\n` grapheme clustering.
  static func isSingleAppendedNewline(_ candidate: String, after previous: String) -> Bool {
    guard candidate.utf8.count == previous.utf8.count + 1,
          candidate.utf8.last == 0x0A else { return false }
    return candidate.utf8.starts(with: previous.utf8)
  }

  /// Clamps a potentially stale `UITextRange` into `0...textStorage.length` so
  /// late input/dictation callbacks after a programmatic clear cannot throw
  /// `NSRangeException` (#186).
  func clampedTextRange(_ range: UITextRange) -> UITextRange? {
    let docLength = textStorage.length
    let rawStart = offset(from: beginningOfDocument, to: range.start)
    let rawEnd = offset(from: beginningOfDocument, to: range.end)
    if rawStart >= 0, rawEnd >= rawStart, rawEnd <= docLength {
      return range
    }
    let clampedStart = min(max(0, rawStart), docLength)
    let clampedEnd = min(max(clampedStart, rawEnd), docLength)
    guard let startPos = position(from: beginningOfDocument, offset: clampedStart),
          let endPos = position(from: beginningOfDocument, offset: clampedEnd) else {
      return nil
    }
    return textRange(from: startPos, to: endPos)
  }

  /// Called from explicit user send/dismiss actions before clearing `draft` so
  /// any active system keyboard dictation or IME composition settles while
  /// `textStorage` still holds its valid pre-clear ranges (#186).
  /// Never called inside SwiftUI's `sizeThatFits` or `updateUIView`.
  func finishInputSessionForProgrammaticSend(keepingFocus: Bool = true) {
    undoManager?.removeAllActions()
    guard isFirstResponder, !isFinishingComposition else {
      hasDictationPlaceholder = false
      return
    }
    let hasMarked = markedTextRange != nil
    let isDictating = hasDictationPlaceholder || textInputMode?.primaryLanguage == "dictation"
    guard hasMarked || isDictating else { return }

    if hasMarked {
      isFinishingComposition = true
      unmarkText()
      isFinishingComposition = false
    }
    hasDictationPlaceholder = false
    guard isDictating else { return }

    if keepingFocus {
      isFinishingComposition = true
      defer { isFinishingComposition = false }
      UIView.performWithoutAnimation {
        let savedRange = selectedRange
        let savedPins = pinsToEnd
        _ = resignFirstResponder()
        if window != nil, isReachable(ignoringFade: true) {
          _ = becomeFirstResponder()
          if selectedRange != savedRange, NSMaxRange(savedRange) <= textStorage.length {
            selectedRange = savedRange
          }
          pinsToEnd = savedPins
        }
      }
    } else {
      // Let the keyboard animate down normally and keep `isFocused` in sync.
      _ = resignFirstResponder()
    }
  }

  func ensureTailLayoutIfNeeded(textLength: Int) {
    let signature = TailLayoutSignature(
      textLength: textLength,
      width: bounds.width,
      topInset: textContainerInset.top
    )
    if lastTailLayoutSignature != signature {
      lastTailLayoutSignature = signature
      if let textLayoutManager, textLength > Self.maxFullLayoutLength {
        let targetSpan = max(bounds.height * 2, 160)
        var coveredHeight: CGFloat = 0
        textLayoutManager.enumerateTextLayoutFragments(
          from: textLayoutManager.documentRange.endLocation,
          options: [.reverse, .ensuresLayout]
        ) { fragment in
          coveredHeight += fragment.layoutFragmentFrame.height
          return coveredHeight < targetSpan
        }
        let usageHeight = ceil(
          textLayoutManager.usageBoundsForTextContainer.maxY + textContainerInset.top + textContainerInset.bottom
        )
        cachedTailHeight = max(contentSize.height, usageHeight)
      } else if textLength > Self.maxFullLayoutLength {
        let visible = CGRect(
          x: 0,
          y: max(0, contentOffset.y - textContainerInset.top),
          width: max(bounds.width, 1),
          height: max(bounds.height * 2, 160)
        )
        layoutManager.ensureLayout(forBoundingRect: visible, in: textContainer)
        let used = ceil(layoutManager.usedRect(for: textContainer).maxY + textContainerInset.top + textContainerInset.bottom)
        cachedTailHeight = max(contentSize.height, used)
      } else {
        cachedTailHeight = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
      }
    }
    if cachedTailHeight > 0, abs(contentSize.height - cachedTailHeight) > 0.5 {
      contentSize.height = cachedTailHeight
    }
  }
}