import SwiftUI

/// Pairing: the words over the field while the computer answers. The title is
/// the header `ResonanceMessage` draws; no live region here, the reducer
/// announces the landing.
struct ResonancePairingPage: View {
  let screen: ResonanceScreen
  let geometry: ResonanceGeometry
  let palette: ResonancePalette
  let onCancel: () -> Void

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      ResonanceAccessibleFlow(geometry: geometry) {
        EmptyView()
      } content: {
        ResonanceMessage(title: "Pairing…", host: screen.host, palette: palette)
          .allowsHitTesting(false)
      } actions: {
        ResonanceQuietButton("Cancel", palette: palette, action: onCancel)
      }
    } else {
      ZStack(alignment: .top) {
        ResonanceMessage(title: "Pairing…", host: screen.host, palette: palette)
          .offset(y: geometry.bottomAnchored(578))
          .allowsHitTesting(false)
        ResonanceActions(bottom: 28) {
          ResonanceQuietButton("Cancel", palette: palette, action: onCancel)
        }
      }
      .resonancePageColumn()
      .ignoresSafeArea()
    }
  }
}

/// Connected: the computer's name over the field, held for a beat before the
/// app shows. No controls; a finger on the words reaches the field.
struct ResonanceConnectedPage: View {
  let screen: ResonanceScreen
  let geometry: ResonanceGeometry
  let palette: ResonancePalette

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let message = ResonanceMessage(
      title: "Connected to\n" + (screen.computerName ?? ""),
      host: screen.host,
      palette: palette
    )
    .allowsHitTesting(false)
    if dynamicTypeSize.isAccessibilitySize {
      ResonanceAccessibleFlow(geometry: geometry) { EmptyView() } content: { message } actions: { EmptyView() }
    } else {
      message
        .offset(y: geometry.bottomAnchored(590))
        .resonancePageColumn()
        .ignoresSafeArea()
    }
  }
}

/// A pairing or connection failure: the scan page's Cancel back at the top,
/// the reason (Markdown parsed, so `code` spans read as code), Try Again and
/// the report copy. The words swap in place when the reason changes.
struct ResonanceFailurePage: View {
  let screen: ResonanceScreen
  let geometry: ResonanceGeometry
  let palette: ResonancePalette
  let onCancel: () -> Void
  let onTryAgain: () -> Void
  let onCopyErrorReport: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var copied = false
  /// The page's own arrival is the root's; only a later change of words
  /// swaps in place.
  @State private var hasAppeared = false
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        ResonanceAccessibleFlow(geometry: geometry) {
          HStack(spacing: 0) {
            ResonanceGlassButton("Cancel", height: 34, palette: palette, action: onCancel)
            Spacer(minLength: 0)
          }
        } content: {
          ResonanceMessage(title: title, subtitle: message, palette: palette)
            .allowsHitTesting(false)
        } actions: {
          actions
        }
      } else {
        ZStack(alignment: .top) {
          cancelRow
          ResonanceMessage(title: title, subtitle: message, palette: palette)
            .offset(y: geometry.bottomAnchored(524))
            .allowsHitTesting(false)
            .id(swapKey)
            .transition(hasAppeared ? swap : .identity)
            .animation(ResonanceTunables.enter.animation(reduceMotion: reduceMotion), value: swapKey)
          ResonanceActions(bottom: 28) { actions }
        }
        .resonancePageColumn()
        .ignoresSafeArea()
      }
    }
    .onAppear { hasAppeared = true }
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(ResonanceTunables.copiedHold.value)) // motion-allow: sleep-visual-timer -- the Copied label's dwell
      copied = false
    }
  }

  @ViewBuilder private var actions: some View {
    ResonancePrimaryButton("Try Again", palette: palette, action: onTryAgain)
    if screen.canCopyErrorReport {
      ResonanceQuietButton(copied ? "Copied" : "Copy Error Report", palette: palette) {
        onCopyErrorReport()
        copied = true
      }
    }
  }

  /// The scanner's nav row, with only its way back.
  private var cancelRow: some View {
    HStack(spacing: 0) {
      ResonanceGlassButton("Cancel", height: 34, palette: palette, action: onCancel)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16)
    .frame(height: 44)
    .offset(y: geometry.top)
  }

  private var title: String { screen.failureTitle ?? "Couldn’t Pair" }

  private var message: AttributedString? {
    guard let text = screen.failureMessage, !text.isEmpty else { return nil }
    return (try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    )) ?? AttributedString(text)
  }

  private var swapKey: String { title + "\n" + (screen.failureMessage ?? "") }

  /// The design's `.swap`: the new words arrive from 6 pt below, soft with
  /// 4 pt of blur, as the old ones are replaced.
  private var swap: AnyTransition {
    guard !reduceMotion else { return .opacity }
    return .asymmetric(
      insertion: .modifier(
        active: MotionPoseModifier(pose: MotionPose(opacity: 0, blur: 4, offset: CGSize(width: 0, height: 6))),
        identity: MotionPoseModifier(pose: .identity)
      ),
      removal: .identity
    )
  }
}

private extension View {
  /// All three pages keep to a 390 pt column, centred on iPad.
  func resonancePageColumn() -> some View {
    frame(maxWidth: 390, maxHeight: .infinity, alignment: .top)
      .frame(maxWidth: .infinity)
  }
}
