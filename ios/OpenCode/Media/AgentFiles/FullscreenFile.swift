import AVFoundation
import Combine
import Dependencies
import SwiftUI

/// A file target, resolved against the document or session that opened it.
nonisolated struct ViewerFile: Equatable, Sendable {
  var reference: AgentFileReference
  var directory: String?
  var serverHome: String? = nil
  var fallbackPaths: [String] = []
  var resolvedTarget: AgentFileReference.Target? = nil

  var target: AgentFileReference.Target? { resolvedTarget ?? reference.target(in: directory, home: serverHome) }

  /// What was attempted, for an actionable "File Not Found" description.
  var triedPath: String { target?.absolutePath ?? reference.path }

  /// The open file's own folder: a document's relative links and images
  /// resolve against it.
  var fileDirectory: String? {
    target.map { ($0.absolutePath as NSString).deletingLastPathComponent }
  }

  /// "opencode-ios/OpenCode", "~/Downloads", or "/tmp": where it lives.
  var locationLabel: String? {
    guard let target else { return nil }
    let parent = (target.absolutePath as NSString).deletingLastPathComponent
    // A Windows target's absolute path is normalized; compare it with the
    // directory normalized the same way.
    let directory = AgentFileReference.comparableDirectory(self.directory)
    if let directory, parent == directory || parent.hasPrefix(directory + "/") {
      let project = (directory as NSString).lastPathComponent
      return parent == directory ? project : project + parent.dropFirst(directory.count)
    }
    if let home = AgentFileReference.home(from: self.directory) ?? serverHome.flatMap({ AgentFileReference.comparableDirectory($0) }),
       parent == home || parent.hasPrefix(home + "/") {
      return "~" + parent.dropFirst(home.count)
    }
    return parent
  }

  /// The reducer consumes ordered transfer events; cancellation stops the transfer.
  func phases(server: OpenCodeServer, confirmedSize: Int64?, export: Bool = false, allowStreaming: Bool = true) -> AsyncStream<Phase> {
    AsyncStream { continuation in
      let work = Task {
        defer { continuation.finish() }
        do {
          if export {
            let url = try await download(server: server) { received, expected in
              continuation.yield(.downloading(received: received, expected: expected))
            }
            continuation.yield(.ready(.quickLook(url), localURL: url))
          } else {
            try await open(server: server, confirmedSize: confirmedSize, allowStreaming: allowStreaming) { continuation.yield($0) }
          }
        } catch {
          if !Task.isCancelled {
            if let fileError = error as? AgentFileError {
              continuation.yield(.failed(fileError))
            } else {
              AppLog.network.error("File open failed: \(OpenCodeClient.logDescription(error))")
              continuation.yield(.failed(.network(AgentFileError.downloadFailedMessage)))
            }
          }
        }
      }
      continuation.onTermination = { _ in work.cancel() }
    }
  }

  /// "Downloading 1.2 MB of 3.1 MB"; before the first bytes, just the size.
  nonisolated static func progressText(received: Int64, expected: Int64?) -> String {
    let total = expected.flatMap { $0 > 0 ? ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) : nil }
    guard received > 0 else { return total.map { "Downloading \($0)" } ?? "Downloading…" }
    let done = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
    return total.map { "Downloading \(done) of \($0)" } ?? "Downloading \(done)"
  }

  /// Blob originals use the same authenticated route as the transcript chip, never `/api/fs/read`.
  private func original(server: OpenCodeServer) -> (request: URLRequest, cacheKey: String)? {
    if let blob = reference.movieBlob {
      guard let request = MediaReferenceResolver.originalRequest(server: server, hash: blob.hash) else { return nil }
      return (request, OpenCodeMediaReference.uri(forHash: blob.hash))
    }
    guard let target, let request = server.fileReadRequest(target) else { return nil }
    return (request, target.absolutePath)
  }

  /// The copy already downloaded to Caches, for a file that doesn't stream
  /// (not video or audio) and isn't a media blob.
  func cachedCopy(server: OpenCodeServer) -> URL? {
    guard !reference.kind.isTimeBased, reference.movieBlob == nil, let (_, key) = original(server: server) else { return nil }
    let url = AgentFileLoader.cacheURL(server: server, absolutePath: key, name: reference.name)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// Expands a leading `~/` against the server's default directory when needed and
  /// returns the updated file plus its authenticated read request.
  func resolveRequest(
    server: OpenCodeServer,
    client: OpenCodeClient,
    onResolved: @Sendable (AgentFileReference.Target) -> Void = { _ in }
  ) async throws -> (file: ViewerFile, request: URLRequest) {
    var activeFile = self
    if activeFile.original(server: server) == nil, reference.isTildePath {
      let defaultDir = await client.defaultDirectory(server)
      try Task.checkCancellation()
      if let home = AgentFileReference.home(from: defaultDir),
         let resolved = reference.target(in: directory, home: home) {
        activeFile.serverHome = home
        activeFile.resolvedTarget = resolved
        onResolved(resolved)
      } else if let directory {
        // Last resort when the server runs under a custom $HOME outside /Users, /home, or /root:
        // newer V2 servers expand a leading ~/ server-side in fs.read.
        let serverExpanded = AgentFileReference.Target(location: directory, relativePath: reference.path, absolutePath: reference.path)
        activeFile.resolvedTarget = serverExpanded
        onResolved(serverExpanded)
      }
    }
    guard let (request, _) = activeFile.original(server: server) else {
      AppLog.network.notice("File open unreadable: tilde=\(reference.isTildePath) relative=\(reference.isRelativeForFallback)")
      throw AgentFileError.unreadable
    }
    return (activeFile, request)
  }

  /// Probes `request`, falling back on 404 to matching transcript tool targets and
  /// a unique `/api/fs/find` hit for relative paths (shared by fullscreen and inline audio).
  func probeWithFallback(
    request: URLRequest,
    server: OpenCodeServer,
    client: OpenCodeClient,
    onResolved: @Sendable (AgentFileReference.Target) -> Void = { _ in }
  ) async throws -> (file: ViewerFile, request: URLRequest, probe: AgentFileProbe) {
    var activeFile = self
    do {
      let probe = try await AgentFileLoader.probe(request, server: server)
      return (activeFile, request, probe)
    } catch AgentFileError.notFound where reference.isRelativeForFallback && activeFile.target?.machine == nil {
      guard let fallback = try await activeFile.probeRelativeFallback(server: server, client: client) else {
        throw AgentFileError.notFound
      }
      activeFile.resolvedTarget = fallback.target
      onResolved(fallback.target)
      return (activeFile, fallback.request, fallback.probe)
    }
  }

  private func open(server: OpenCodeServer, confirmedSize: Int64?, allowStreaming: Bool = true, update: @escaping @Sendable (Phase) -> Void) async throws {
    @Dependency(\.openCodeClient) var client
    var (activeFile, request) = try await resolveRequest(server: server, client: client) { update(.resolved($0)) }
    // A file opened again shows its copy at once (no probe or download wait),
    // then one conditional read asks whether it changed: 304 keeps what's
    // shown, a changed file replaces it, a 404 says Not found, and an offline
    // failure keeps the copy.
    if confirmedSize == nil, let copy = activeFile.cachedCopy(server: server) {
      update(.ready(await activeFile.content(at: copy), localURL: copy))
      let before = Self.modified(copy)
      let url: URL
      do {
        url = try await activeFile.download(server: server) { _, _ in }
      } catch AgentFileError.notFound {
        try Task.checkCancellation()
        update(.failed(.notFound))
        return
      } catch {
        try Task.checkCancellation()
        return
      }
      try Task.checkCancellation()
      if Self.modified(url) != before { update(.ready(await activeFile.content(at: url), localURL: url)) }
      return
    }
    let expectedSize: Int64?
    if let confirmedSize {
      expectedSize = confirmedSize
    } else {
      let probed = try await activeFile.probeWithFallback(request: request, server: server, client: client) { update(.resolved($0)) }
      activeFile = probed.file
      request = probed.request
      let probe = probed.probe
      try Task.checkCancellation()
      if allowStreaming, reference.kind.isTimeBased, probe.supportsRanges {
        let loader = StreamingFileLoader(request: request, server: server, mime: reference.movieBlob?.mime ?? probe.mime, fileName: reference.name)
        guard let asset = loader.makeAsset() else {
          loader.invalidate()
          throw AgentFileError.unreadable
        }
        let playback = await FilePlayback(player: AVPlayer(playerItem: AVPlayerItem(asset: asset)), loader: loader)
        update(.ready(.player(playback), localURL: nil))
        return
      }
      let size = [reference.movieBlob?.byteCount, probe.size].compactMap { $0 }.filter { $0 >= 0 }.max()
      if reference.movieBlob != nil && size == nil { throw AgentFileError.unreadable }
      if let size, size > AgentFileLoader.confirmationBytes {
        update(.confirmLarge(size: size))
        return
      }
      expectedSize = size
    }
    update(.downloading(received: 0, expected: expectedSize))
    let url = try await activeFile.download(server: server) { received, expected in
      update(.downloading(received: received, expected: expected ?? expectedSize))
    }
    try Task.checkCancellation()
    let content = await activeFile.content(at: url)
    try Task.checkCancellation()
    update(.ready(content, localURL: url))
  }

  private func probeRelativeFallback(
    server: OpenCodeServer,
    client: OpenCodeClient
  ) async throws -> (target: AgentFileReference.Target, request: URLRequest, probe: AgentFileProbe)? {
    let directPath = target?.absolutePath
    let toolTargets = AgentFileLookup.matchingToolTargets(
      for: reference,
      in: directory,
      home: serverHome,
      candidates: fallbackPaths,
      excluding: directPath,
      maxCount: 2
    )
    for candidate in toolTargets {
      try Task.checkCancellation()
      guard let candidateRequest = server.fileReadRequest(candidate) else { continue }
      do {
        let probe = try await AgentFileLoader.probe(candidateRequest, server: server)
        AppLog.network.notice("File fallback matched tool path: insideSession=\(AgentImagePlan.isInside(candidate, directory: directory))")
        return (candidate, candidateRequest, probe)
      } catch AgentFileError.notFound {
        continue
      }
    }
    guard let directory else { return nil }
    try Task.checkCancellation()
    let query = AgentFileLookup.normalizedRelative(reference.path)
    let found = try? await NetworkRetry.$policy.withValue(.once) {
      try await client.findFiles(server, directory, query, AgentFileCheckClient.findLimit)
    }
    try Task.checkCancellation()
    guard let files = found,
          let unique = AgentFileLookup.uniqueFindMatch(for: reference, in: files, directory: directory),
          unique.absolutePath != directPath,
          let uniqueRequest = server.fileReadRequest(unique)
    else { return nil }
    do {
      let probe = try await AgentFileLoader.probe(uniqueRequest, server: server)
      AppLog.network.notice("File fallback matched unique find result")
      return (unique, uniqueRequest, probe)
    } catch AgentFileError.notFound {
      return nil
    }
  }

  private func content(at url: URL) async -> Content {
    switch reference.kind {
    case .video, .audio:
      return await .player(FilePlayback(player: AVPlayer(url: url)))
    case .image:
      return await Self.loadImage(at: url).map(Content.image) ?? .quickLook(url)
    case .text:
      let markdown = AgentTextDocument.markdownExtensions.contains(AttachmentFileType.fileExtension(reference.name)) && reference.line == nil
      return await Self.loadTextContent(at: url, fileName: reference.name, focusLine: reference.line, isMarkdown: markdown) ?? .quickLook(url)
    case .pdf, .document:
      return .quickLook(url)
    }
  }

  private static func modified(_ url: URL) -> Date? {
    try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
  }

  func download(server: OpenCodeServer, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
    guard let (request, key) = original(server: server) else { throw AgentFileError.unreadable }
    let url = AgentFileLoader.cacheURL(server: server, absolutePath: key, name: reference.name)
    return try await AgentFileLoader.download(request, to: url, server: server, progress: progress)
  }

  nonisolated enum Content: Equatable, Sendable {
    case player(FilePlayback)
    /// Shown like a transcript image: zoomable, dragged down to dismiss.
    case image(UIImage)
    case quickLook(URL)
    case text(AgentTextDocument)
    /// Rendered like a reply, with the source a toggle away.
    case markdown([OpenCodeMarkdownBlock], source: AgentTextDocument)
  }

  nonisolated enum Phase: Equatable, Sendable {
    case opening
    case resolved(AgentFileReference.Target)
    case downloading(received: Int64, expected: Int64?)
    case confirmLarge(size: Int64)
    /// `localURL` is the downloaded copy, for Share; nil while streaming.
    case ready(Content, localURL: URL?)
    case failed(AgentFileError)
  }

  /// Decoded here, at most `ImageDownsampling.viewerMaxPixels`: a huge
  /// render or panorama never takes hundreds of megabytes. Share sends the
  /// file itself, at full size.
  @concurrent
  static func loadImage(at url: URL) async -> UIImage? {
    ImageDownsampling.viewerImage(contentsOf: url)
  }

  @concurrent
  static func loadTextContent(
    at url: URL,
    fileName: String,
    focusLine: Int?,
    isMarkdown: Bool
  ) async -> Content? {
    autoreleasepool {
      guard let source = AgentFileLoader.readText(at: url) else { return nil }
      let document = AgentTextDocument(source: source, fileName: fileName, focusLine: focusLine)
      let renderMarkdown = isMarkdown && !document.usesLazyTextView
      return renderMarkdown ? .markdown(OpenCodeMarkdownBlock.blocks(from: source), source: document) : .text(document)
    }
  }
}

/// The lifetime of one playback and its audio session follows the loaded content.
@MainActor @Observable final class FilePlayback: Equatable {
  nonisolated static func == (lhs: FilePlayback, rhs: FilePlayback) -> Bool { lhs === rhs }

  let player: AVPlayer
  let loader: StreamingFileLoader?
  private(set) var isItemReady = false
  private(set) var failure: AgentFileError?
  @ObservationIgnored private var observations = Set<AnyCancellable>()
  private let holder: AudioSessionOwner.Holder
  private let audio: MediaPlaybackAudio

  init(player: AVPlayer, loader: StreamingFileLoader? = nil, audio: MediaPlaybackAudio? = nil) {
    @Dependency(\.audioSessionOwner) var owner
    @Dependency(\.mediaPlaybackAudio) var defaultAudio
    @Dependency(\.inlineAudioPlayer) var inlineAudio
    inlineAudio.pause()
    let resolvedAudio = audio ?? defaultAudio
    self.player = player
    self.loader = loader
    self.audio = resolvedAudio
    let sessionOwner = owner
    holder = sessionOwner.holder(deactivate: resolvedAudio.deactivate)
    player.publisher(for: \.currentItem)
      .map { @Sendable item in
        item?.publisher(for: \.status).eraseToAnyPublisher() ?? Just(.unknown).eraseToAnyPublisher()
      }
      .switchToLatest()
      .sink { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          // A queued notification may belong to the previous item.
          let status = self.player.currentItem?.status
          let ready = status == .readyToPlay
          if isItemReady != ready { isItemReady = ready }
          if status == .failed, self.failure == nil {
            self.failure = Self.playbackFailure(itemError: self.player.currentItem?.error, loader: self.loader)
          }
        }
      }
      .store(in: &observations)
    resolvedAudio.perform { [holder, weak self] in
      do { try holder.activate { try resolvedAudio.activate(sessionOwner.activeCount > 1) } }
      catch { holder.release() }
      Task { @MainActor [weak self] in
        guard let self else { return }
        resolvedAudio.play(self.player)
      }
    }
  }

  /// Maps an `AVPlayerItem` failure and any `StreamingFileLoader` status rejection
  /// into a sanitized `AgentFileError`, logging the underlying error description safely.
  nonisolated static func playbackFailure(
    itemError: (any Error)?,
    loader: StreamingFileLoader?,
    logPrefix: String = "File playback failed"
  ) -> AgentFileError {
    if let loaderError = loader?.failureError {
      return loaderError
    }
    if let fileError = itemError as? AgentFileError {
      return fileError
    }
    let streaming = loader != nil
    if let itemError {
      AppLog.network.error("\(logPrefix): streaming=\(streaming) \(OpenCodeClient.logDescription(itemError))")
    } else {
      AppLog.network.error("\(logPrefix): streaming=\(streaming)")
    }
    return .network(AgentFileError.playbackFailedMessage)
  }

  nonisolated deinit {
    player.pause()
    loader?.invalidate()
    audio.perform { [holder] in holder.release() }
  }
}
