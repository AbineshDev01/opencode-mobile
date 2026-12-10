import SwiftUI

/// Live tunables for the experimental horizontal media carousel (`ExperimentalFeature.mediaCarousel`).
nonisolated enum MediaCarouselTunables {
  /// The Tuning Panel sections it registers (the key segment after the group), in order.
  static let sectionTitles = ["Carousel"]

  static let cardHeight = Tunable<CGFloat>("transcript.carousel.cardHeight", "Carousel height (pt)", default: 260, in: 180...360, step: 4)
  static let cardCornerRadius = Tunable<CGFloat>("transcript.carousel.cardCornerRadius", "Card radius (pt)", default: 12, in: 0...24, step: 1)
  static let cardSpacing = Tunable<CGFloat>("transcript.carousel.cardSpacing", "Card spacing (pt)", default: 8, in: 2...20, step: 1)
  static let minCardWidth = Tunable<CGFloat>("transcript.carousel.minCardWidth", "Min card width (pt)", default: 140, in: 100...220, step: 4)
  static let maxCardWidth = Tunable<CGFloat>("transcript.carousel.maxCardWidth", "Max card width (pt)", default: 300, in: 220...380, step: 4)

  static func register(in store: TuningStore = .shared) {
    store.register(cardHeight, cardCornerRadius, cardSpacing, minCardWidth, maxCardWidth)
  }
}

/// Pure aspect-to-width clamping math for uniform-height peeking cards in `MediaCarouselStrip`.
nonisolated enum MediaCarouselLayout {
  static var defaultCardHeight: CGFloat { MediaCarouselTunables.cardHeight.defaultValue }
  static var defaultCornerRadius: CGFloat { MediaCarouselTunables.cardCornerRadius.defaultValue }
  static var defaultSpacing: CGFloat { MediaCarouselTunables.cardSpacing.defaultValue }
  static var defaultMinCardWidth: CGFloat { MediaCarouselTunables.minCardWidth.defaultValue }
  static var defaultMaxCardWidth: CGFloat { MediaCarouselTunables.maxCardWidth.defaultValue }
  static let maxViewportWidthFraction: CGFloat = 0.78
  /// Thumbnail long-edge decode bound (px) for crisp 260 pt @3x carousel cards.
  static let cardThumbnailLongEdge: Int = 960
  /// Fallback shape when an image's dimensions are unknown or invalid.
  static let fallbackAspect: CGFloat = 1

  /// Computes a card's width from its aspect ratio at `cardHeight`, clamped to
  /// `[minWidth, min(viewportWidth * 0.78, maxWidth)]` so portrait, square, and
  /// landscape cards stay balanced and the next card always peeks cleanly.
  static func cardWidth(
    aspect: CGFloat?,
    cardHeight: CGFloat = defaultCardHeight,
    viewportWidth: CGFloat,
    minWidth: CGFloat = defaultMinCardWidth,
    maxWidth: CGFloat = defaultMaxCardWidth
  ) -> CGFloat {
    let resolvedAspect: CGFloat = if let aspect, aspect.isFinite, aspect > 0 {
      aspect
    } else {
      fallbackAspect
    }
    let resolvedHeight = cardHeight.isFinite && cardHeight > 0 ? cardHeight : defaultCardHeight
    let rawWidth = resolvedHeight * resolvedAspect
    let resolvedMax = maxWidth.isFinite && maxWidth > 0 ? maxWidth : defaultMaxCardWidth
    let viewportCap: CGFloat = if viewportWidth.isFinite, viewportWidth > 0 {
      min(viewportWidth * maxViewportWidthFraction, resolvedMax)
    } else {
      resolvedMax
    }
    let upperBound = max(1, viewportCap)
    let resolvedMin = minWidth.isFinite && minWidth > 0 ? minWidth : defaultMinCardWidth
    let lowerBound = min(max(1, resolvedMin), upperBound)
    return min(max(rawWidth, lowerBound), upperBound)
  }

  static func cardSize(
    aspect: CGFloat?,
    cardHeight: CGFloat = defaultCardHeight,
    viewportWidth: CGFloat,
    minWidth: CGFloat = defaultMinCardWidth,
    maxWidth: CGFloat = defaultMaxCardWidth
  ) -> CGSize {
    let resolvedHeight = cardHeight.isFinite && cardHeight > 0 ? cardHeight : defaultCardHeight
    return CGSize(
      width: cardWidth(
        aspect: aspect,
        cardHeight: resolvedHeight,
        viewportWidth: viewportWidth,
        minWidth: minWidth,
        maxWidth: maxWidth
      ),
      height: resolvedHeight
    )
  }
}

/// Bridges horizontal carousel scroll changes to `AgentImageVisibility` outside
/// View bodies so off-screen agent images scrolling in from the right wake up.
private enum MediaCarouselVisibility {
  static func notifyScroll() {
    AgentImageVisibility.shared.setNeedsUpdate()
  }
}

/// Full-bleed horizontal carousel of uniform-height peeking image cards.
/// Leading card aligns flush with the transcript prose column (`TranscriptMetrics.contentGutter`)
/// while subsequent and scrolled cards bleed edge-to-edge across the screen.
struct MediaCarouselStrip<Item: Identifiable, Content: View>: View {
  let stripID: String
  let items: [Item]
  let aspect: (_ index: Int, _ item: Item) -> CGFloat?
  @ViewBuilder let card: (_ index: Int, _ item: Item, _ size: CGSize, _ cornerRadius: CGFloat) -> Content

  @Environment(\.transcriptLayoutTuning) private var layoutTuning

  var body: some View {
    let gutter = layoutTuning.contentGutter
    let cardHeight = MediaCarouselTunables.cardHeight.value
    let cornerRadius = MediaCarouselTunables.cardCornerRadius.value
    let spacing = MediaCarouselTunables.cardSpacing.value
    let minWidth = MediaCarouselTunables.minCardWidth.value
    let maxWidth = MediaCarouselTunables.maxCardWidth.value

    GeometryReader { proxy in
      let viewportWidth = proxy.size.width
      ScrollView(.horizontal) {
        LazyHStack(spacing: spacing) {
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let size = MediaCarouselLayout.cardSize(
              aspect: aspect(index, item),
              cardHeight: cardHeight,
              viewportWidth: viewportWidth,
              minWidth: minWidth,
              maxWidth: maxWidth
            )
            card(index, item, size, cornerRadius)
              .frame(width: size.width, height: size.height)
          }
        }
        .padding(.horizontal, gutter)
      }
      .id(stripID)
      .scrollIndicators(.hidden)
      .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, _ in
        MediaCarouselVisibility.notifyScroll()
      }
    }
    .frame(height: cardHeight)
    .padding(.horizontal, -gutter)
  }
}