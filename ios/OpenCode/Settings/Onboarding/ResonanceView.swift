import ComposableArchitecture
import Foundation
import SwiftUI

/// The Resonance onboarding's root: the field under every page, the page the
/// store says shows, the scanner's camera over the field, and the Add Server
/// sheet and deep link alert over it all. Only this file reads
/// `AppFeature.State.resonanceScreen` and sends `ResonanceFeature` actions.
struct ResonanceView: View {
  @Bindable var store: StoreOf<AppFeature>
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  /// The field's touch channel, one for the view's life.
  @State private var fieldInput = ResonanceFieldInput()
  /// Where the onboarding title lands over larger Dynamic Type; the field
  /// clears it instead of the design's 491.
  @State private var titleTop: CGFloat?

  var body: some View {
    GeometryReader { proxy in
      let screen = store.resonanceScreen
      // The reader stays inside the safe area so it reports it; the pages ignore it.
      let insets = proxy.safeAreaInsets
      let geometry = ResonanceGeometry(
        size: CGSize(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height + insets.top + insets.bottom),
        safeTop: insets.top
      )
      let palette = ResonancePalette.make(
        dark: colorScheme == .dark,
        increasedContrast: colorSchemeContrast == .increased
      )
      let pagePalette = screen.isOverCamera
        ? palette.overCamera(increasedContrast: colorSchemeContrast == .increased)
        : palette
      let measuredTextTop = screen.page == .onboarding ? titleTop : nil
      let pageID = pageKind(screen.page)

      ZStack {
        palette.canvas

        if screen.isOverCamera {
          ResonanceCameraFeed(isRunning: scenePhase == .active) { code in
            store.send(.resonance(.codeFound(code)))
          }
          ResonanceViewfinder(
            center: CGPoint(x: geometry.midX, y: geometry.placement(.scanLive).markY),
            isLocked: screen.isLocked,
            palette: palette
          )
        }

        ResonanceFieldView(
          scene: ResonanceFieldScene.make(
            screen,
            geometry: geometry,
            measuredTextTop: measuredTextTop,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            highContrast: colorSchemeContrast == .increased
          ),
          input: fieldInput
        )
        // The deep link alert puts the field out of focus with the page (the design's `.fx` blur).
        .blur(radius: pageBlur(for: screen))
        .animation(ResonanceTunables.glide.animation(reduceMotion: reduceMotion), value: pageBlur(for: screen))

        // A page's words don't take touches, so a finger on them reaches the
        // field; the sheet and the alert stop it.
        Color.clear
          .contentShape(.rect)
          .resonanceFieldTouches(fieldInput)
          .allowsHitTesting(screen.deepLink == nil && !screen.isManualOpen)

        ZStack {
          page(screen, geometry: geometry, palette: pagePalette)
            // Over the camera the glass is the dark one in either theme, as the design draws it.
            .environment(\.colorScheme, screen.isOverCamera ? .dark : colorScheme)
            .id(pageID)
            .transition(pageTransition(onboarding: pageID == .onboarding))
        }
        .animation(ResonanceTunables.enter.animation(reduceMotion: reduceMotion), value: pageID)
        // The alert softens the page under it; the field softens itself.
        .blur(radius: pageBlur(for: screen))
        .animation(ResonanceTunables.glide.animation(reduceMotion: reduceMotion), value: pageBlur(for: screen))

        if screen.isManualOpen {
          ResonanceManualSheet(
            screen: screen,
            geometry: geometry,
            palette: palette,
            link: $store.serverURL,
            name: $store.serverName,
            onCancel: { store.send(.resonance(.manualCancelTapped)) },
            onPaste: { store.send(.resonance(.manualPasteTapped)) },
            onConnect: { store.send(.resonance(.connectTapped)) }
          )
          .transition(sheetTransition(height: geometry.size.height - (
            dynamicTypeSize.isAccessibilitySize
              ? geometry.top + ResonanceGeometry.accessibleBand
              : geometry.bottomAnchored(372)
          )))
        }

        if let deepLink = screen.deepLink {
          ResonanceDeepLinkAlert(
            deepLink: deepLink,
            geometry: geometry,
            palette: palette,
            onCancel: { store.send(.pairingCancelled(id: deepLink.id)) },
            onPair: { store.send(.pairingConfirmed(id: deepLink.id)) }
          )
          .transition(alertTransition)
        }
      }
      .ignoresSafeArea()
      .coordinateSpace(.named(ResonanceFieldView.coordinateSpace))
      .animation(ResonanceTunables.sheet.animation(reduceMotion: reduceMotion), value: screen.isManualOpen)
      .animation(ResonanceTunables.alert.animation(reduceMotion: reduceMotion), value: screen.deepLink != nil)
      .onAppear {
        ResonanceTunables.register()
        fieldInput.prepare()
        store.send(.resonance(.appeared))
      }
      .onDisappear {
        fieldInput.touchEnded()
        store.send(.resonance(.disappeared))
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active {
          store.send(.resonance(.sceneBecameActive))
        } else {
          fieldInput.touchEnded()
        }
      }
      .tuningContext(.resonance)
      .screenName("Onboarding")
    }
  }

  /// What shows, by kind: a pairing step change keeps the page and its place.
  private enum PageID: Hashable {
    case onboarding, scan, pairing, connected, failure
  }

  private func pageKind(_ page: ResonanceScreen.Page) -> PageID {
    switch page {
    case .onboarding: .onboarding
    case .scan: .scan
    case .pairing: .pairing
    case .connected: .connected
    case .failure: .failure
    }
  }

  @ViewBuilder
  private func page(
    _ screen: ResonanceScreen, geometry: ResonanceGeometry, palette: ResonancePalette
  ) -> some View {
    switch screen.page {
    case .onboarding:
      ResonanceOnboardingPage(
        mode: screen.mode,
        geometry: geometry,
        palette: palette,
        measuredTitleTop: $titleTop,
        onMode: { store.send(.resonance(.modeTapped($0))) },
        onScan: { store.send(.resonance(.scanTapped)) },
        onAddManually: { store.send(.resonance(.addManuallyTapped)) },
        onCopyCommand: { store.send(.copyTextTapped("opencode pair --remote")) }
      )
    case .scan:
      ResonanceScanPage(
        screen: screen,
        geometry: geometry,
        palette: palette,
        onCancel: { store.send(.resonance(.cancelScanTapped)) },
        onPaste: { store.send(.pastePairingCodeTapped) },
        onOpenSettings: { store.send(.resonance(.openSettingsTapped)) },
        onLabViewfinderTap: labViewfinderTap
      )
    case .pairing:
      ResonancePairingPage(
        screen: screen,
        geometry: geometry,
        palette: palette,
        onCancel: { store.send(.resonance(.cancelPairingTapped)) }
      )
    case .connected:
      ResonanceConnectedPage(screen: screen, geometry: geometry, palette: palette)
    case .failure:
      ResonanceFailurePage(
        screen: screen,
        geometry: geometry,
        palette: palette,
        onCancel: { store.send(.resonance(.failureCancelTapped)) },
        onTryAgain: { store.send(.resonance(.tryAgainTapped)) },
        onCopyErrorReport: {
          guard let report = store.state.errorReport(
            appVersion: AppVersion.current.version,
            build: AppVersion.current.build,
            generatedAt: .now
          ) else { return }
          store.send(.copyTextTapped(report))
        }
      )
    }
  }

  /// The DEBUG lab's stand-in camera reads the clipboard when its finder is tapped.
  private var labViewfinderTap: (() -> Void)? {
    #if DEBUG
    guard ProcessInfo.processInfo.environment["OPENCODE_LAB_CAMERA"] != nil else { return nil }
    return { store.send(.resonance(.labViewfinderTapped)) }
    #else
    return nil
    #endif
  }

  /// The design's page change (`[data-view]` in style.css): a page leaving
  /// fades out moving 10 pt down (the onboarding page 8 pt up), and the new
  /// one fades in from 10 pt below, its fade .12 s and its travel .08 s behind.
  private func pageTransition(onboarding: Bool) -> AnyTransition {
    let enter = ResonanceTunables.enter
    let exit = ResonanceTunables.exit
    return .asymmetric(
      insertion: .opacity
        .animation(enter.animation(reduceMotion: reduceMotion, delay: reduceMotion ? 0 : 0.12))
        .combined(with: .offset(y: MotionReduce.offset(10, reduceMotion: reduceMotion))
          .animation(enter.animation(reduceMotion: reduceMotion, delay: reduceMotion ? 0 : 0.08))),
      removal: .opacity
        .animation(exit.animation(reduceMotion: reduceMotion))
        .combined(with: .offset(y: MotionReduce.offset(onboarding ? -8 : 10, reduceMotion: reduceMotion))
          .animation(exit.animation(reduceMotion: reduceMotion)))
    )
  }

  /// The Add Server sheet rises from below on `sheet`; the scrim comes with
  /// it, as both live in the sheet view.
  private func sheetTransition(height: CGFloat) -> AnyTransition {
    let animation = ResonanceTunables.sheet.animation(reduceMotion: reduceMotion)
    let rise = MotionReduce.offset(height, reduceMotion: reduceMotion)
    return .asymmetric(
      insertion: .opacity.animation(animation).combined(with: .offset(y: rise).animation(animation)),
      removal: .opacity.animation(animation).combined(with: .offset(y: rise).animation(animation))
    )
  }

  /// The deep link alert arrives out of a 0.9 scale and fades on `alert`.
  private var alertTransition: AnyTransition {
    let animation = ResonanceTunables.alert.animation(reduceMotion: reduceMotion)
    return .opacity
      .animation(animation)
      .combined(with: .scale(scale: MotionReduce.scale(0.9, reduceMotion: reduceMotion)).animation(animation))
  }

  private func pageBlur(for screen: ResonanceScreen) -> CGFloat {
    MotionReduce.blur(
      screen.deepLink == nil ? 0 : CGFloat(ResonanceTunables.deepLinkBlur.value),
      reduceMotion: reduceMotion
    )
  }
}

/// “Pair with your computer” (`.ob`): the Desktop or CLI steps, Scan Code and
/// Add Server Manually, over the field. Its column hangs from the actions, so
/// larger Dynamic Type raises the title, which the field then clears.
private struct ResonanceOnboardingPage: View {
  let mode: ResonanceFeature.Mode
  let geometry: ResonanceGeometry
  let palette: ResonancePalette
  @Binding var measuredTitleTop: CGFloat?
  let onMode: (ResonanceFeature.Mode) -> Void
  let onScan: () -> Void
  let onAddManually: () -> Void
  let onCopyCommand: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// The design's steps end 150 pt above the screen's bottom: the actions'
  /// 28 pt inset, their 100 pt, and the 22 pt between them.
  private static let stepsBottom: CGFloat = 150

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      ResonanceAccessibleFlow(geometry: geometry) {
        EmptyView()
      } content: {
        column
      } actions: {
        actions
      }
    } else {
      ZStack(alignment: .bottom) {
        column
          .frame(maxHeight: .infinity, alignment: .bottom)
          .padding(.bottom, Self.stepsBottom)
        ResonanceActions(bottom: 28) { actions }
      }
      .frame(maxWidth: 390)
      .frame(maxWidth: .infinity)
    }
  }

  @ViewBuilder private var actions: some View {
    ResonancePrimaryButton("Scan Code", glyph: .scan, palette: palette, action: onScan)
    ResonanceQuietButton("Add Server Manually", palette: palette, action: onAddManually)
  }

  /// Title, the Desktop/CLI choice and its steps: the title's 31 pt line box,
  /// 10 to the control's 44 pt frame (6 of it above its 32 pt track), 18 to
  /// the steps' 100 pt, each less the fraction of a point SF sets its glyphs
  /// higher than the browser does in the same line box (measured at 844).
  private var column: some View {
    VStack(spacing: 0) {
      title
        .padding(.bottom, 9.6)
      ResonanceSegmentedControl(selection: mode, palette: palette, onSelect: onMode)
        .padding(.bottom, 17.4)
      steps
    }
    .padding(.horizontal, 24)
  }

  private var title: some View {
    Text("Pair with your computer")
      .resonanceText(.title)
      .foregroundStyle(palette.fg)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .allowsHitTesting(false)
      .accessibilityAddTraits(.isHeader)
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .named(ResonanceFieldView.coordinateSpace)).minY
      } action: { top in
        // Accessibility sizes scroll the title; the field keeps the design's place.
        measuredTitleTop = dynamicTypeSize > .large && !dynamicTypeSize.isAccessibilitySize ? top : nil
      }
  }

  /// Both lists share the wider one's width and left edge (the command well
  /// stretches to it, as the design's grid column does); the 100 pt block
  /// shows one, centred and free to overflow as the CLI list does by a point
  /// or two, the other waiting clear and soft 18 pt to its side.
  private var steps: some View {
    ZStack(alignment: .leading) {
      desktopSteps(shown: mode == .desktop)
      cliSteps(shown: mode == .cli)
    }
    .modifier(StepsBlock(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize))
    .animation(ResonanceTunables.steps.animation(reduceMotion: reduceMotion), value: mode)
  }

  /// The design's rows are 12 pt apart, and each grows by the step number's
  /// baseline offset (`align-items: baseline`), which the browser's SF Mono
  /// metrics make 0.65 pt larger than SwiftUI's.
  private static let rowGap: CGFloat = 12.65

  private func desktopSteps(shown: Bool) -> some View {
    VStack(alignment: .leading, spacing: Self.rowGap) {
      step(1, "Open **OpenCode** on your computer")
      step(2, "Go to **Settings → Pairing**")
      step(3, "Click **Pair device**")
    }
    .modifier(StepsPose(hidden: !shown, x: -18, reduceMotion: reduceMotion))
  }

  private func cliSteps(shown: Bool) -> some View {
    VStack(alignment: .leading, spacing: Self.rowGap - 4) {
      step(1, "Run in your terminal", command: "opencode pair --remote")
      step(2, "Scan the QR code it prints")
    }
    .modifier(StepsPose(hidden: !shown, x: 18, reduceMotion: reduceMotion))
  }

  /// One numbered step: a 25 pt number column and its words (with the command
  /// well under the first CLI step, 4 pt above its 44 pt frame). The row reads
  /// as one element, “1, Open OpenCode on your computer”.
  private func step(_ number: Int, _ markdown: String, command: String? = nil) -> some View {
    let text = stepText(markdown)
    return HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text("\(number)")
        .resonanceText(.stepNumber)
        .foregroundStyle(palette.fg3)
        .frame(width: 25, alignment: .leading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 0) {
        Text(text)
          .resonanceText(.body)
          .foregroundStyle(palette.fg2)
          .fixedSize(horizontal: false, vertical: true)
          .allowsHitTesting(false)
          .accessibilityLabel("\(number), \(String(text.characters))")
        if let command {
          // The design's 8 pt margin under the row's baseline-grown line (1.33 pt), less the 4 pt of target above the well.
          ResonanceCommandButton(command: command, palette: palette, onCopy: onCopyCommand)
            .padding(.top, 5.33)
        }
      }
    }
  }

  /// The row's words with its `strong` runs in the design's weight and the
  /// field's foreground (`.steps strong`).
  private func stepText(_ markdown: String) -> AttributedString {
    var text = (try? AttributedString(
      markdown: markdown,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    )) ?? AttributedString(markdown)
    let strong = text.runs.compactMap { run in
      run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true ? run.range : nil
    }
    let font = ResonanceTextStyle.strong.font(dynamicTypeSize)
    for range in strong {
      text[range].foregroundColor = palette.fg
      text[range].font = font
    }
    return text
  }
}

/// The 100 pt steps block, centred at the lists' own width; under accessibility
/// text sizes the lists wrap to the column instead and the block grows.
private struct StepsBlock: ViewModifier {
  let isAccessibilitySize: Bool

  func body(content: Content) -> some View {
    if isAccessibilitySize {
      content
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
    } else {
      content
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity)
        .frame(height: 100)
    }
  }
}

/// The steps list that isn't showing: clear and pushed 18 pt to its side
/// (CLI right, Desktop left), soft with 4 pt of blur, out of touch and VoiceOver.
private struct StepsPose: ViewModifier {
  let hidden: Bool
  let x: CGFloat
  let reduceMotion: Bool

  func body(content: Content) -> some View {
    content
      .opacity(hidden ? 0 : 1)
      .offset(x: MotionReduce.offset(hidden ? x : 0, reduceMotion: reduceMotion))
      .blur(radius: MotionReduce.blur(hidden ? 4 : 0, reduceMotion: reduceMotion))
      .allowsHitTesting(!hidden)
      .accessibilityHidden(hidden)
  }
}
