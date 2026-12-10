import Foundation
import Observation
import UIKit
import UniformTypeIdentifiers

@MainActor @Observable
final class ShareModel {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor

  struct SharedImage: Identifiable {
    let id: UUID
    let jpeg: Data
    let preview: UIImage
  }

  struct PreparedSend {
    let targets: ShareTargets
    let destination: Destination
    let server: OpenCodeServer
    let request: ShareSendRequest
    let text: String
    let imageCount: Int
    let fileCount: Int
  }

  enum Phase: Equatable {
    case composing
    case sending
    case sent
    /// Didn't go: the problem, with Try Again (when worth it) and Send Later.
    case failed(ShareComposition.Problem)
    /// Saved for the app; opening it is under way.
    case continuing
    /// Saved for the app, but it couldn't be opened from here.
    case continueManually
  }

  typealias Destination = ShareComposition.Destination

  let targets: ShareTargets?
  let dictation: ShareDictationController
  private let credentials: ShareCredentials?
  private let store: ShareHandoffStore?
  private let sender: (OpenCodeServer) -> ShareSender
  @ObservationIgnored var onDictationSendReady: (() -> Void)?
  var images: [SharedImage] = []
  var files: [ComposerStagedFile] = []
  /// Shared text and links, in the order they were shared.
  var sharedText: [String] = []
  var message = ""
  var destination: Destination?
  var phase = Phase.composing
  var isLoading = true
  var skippedImageCount = 0
  var skippedFileCount = 0
  var saveError: String?
  /// The app the sheet is over is in front: the dictation bar's scope and
  /// hold circle draw only while it is, and dictation never sends from behind it.
  var isHostActive = true {
    didSet {
      dictation.isHostActive = isHostActive
      // Never sent from behind the host app: the words wait in the draft.
      if !isHostActive { sendsAfterLoading = false }
    }
  }
  /// Dictation finished to send while the shared items were still loading:
  /// it goes once they have, and the sheet waits as if sending.
  private(set) var sendsAfterLoading = false
  /// One ID per message and destination: Try Again sends it again under the
  /// same ones; choosing another session makes new ones.
  private var messageID = ShareSendRequest.newMessageID()
  private var newSessionID = ServerID.newSessionID()
  /// Set once a send may have reached the server, so Send Later's send
  /// can't land twice.
  private var mayHaveReachedServer = false

  init(
    targets: ShareTargets?,
    credentials: ShareCredentials?,
    store: ShareHandoffStore?,
    conversation: String? = nil,
    isDictationEnabled: Bool = ShareDictationSettings.isEnabled(),
    dictationClient: ShareDictationClient = .noop,
    sender: @escaping (OpenCodeServer) -> ShareSender = { ShareSender(server: $0) }
  ) {
    let dictation = ShareDictationController(
      isEnabled: isDictationEnabled,
      client: dictationClient
    )
    self.targets = targets
    self.dictation = dictation
    // Credentials for another server than the sessions offered never send.
    self.credentials = credentials.flatMap { $0.serverID == targets?.serverID ? $0 : nil }
    self.store = store
    self.sender = sender
    destination = targets.flatMap { ShareComposition.initialDestination($0, conversation: conversation) }
    dictation.bind(
      readDraft: { [weak self] in self?.message ?? "" },
      writeDraft: { [weak self] text in self?.message = text },
      onSendReady: { [weak self] in self?.dictationSendReady() }
    )
  }

  var serverName: String { targets?.serverName ?? "your server" }

  var hasContent: Bool {
    !images.isEmpty || !files.isEmpty || !composedText.isEmpty
  }

  /// True once an HTTP send or app handoff has actually begun (toolbar Cancel locks here,
  /// whereas `dictation.isFinishingToSend` still allows cancelling before any send starts).
  var isSendingOrSaving: Bool {
    switch phase {
    case .sending, .sent, .continuing: true
    default: false
    }
  }

  var isBusy: Bool {
    isSendingOrSaving || dictation.isFinishingToSend || sendsAfterLoading
  }

  /// Saved for the app: only Done (or Cancel) is left.
  private var isSaved: Bool { phase == .continueManually }

  var canDictate: Bool {
    dictation.isEnabled && !isBusy && !isSaved && !dictation.isActive
  }

  /// The mic stays in the composer from a press until its recording ends:
  /// it owns the finger while held, under the dictation bar.
  var showsMic: Bool {
    canDictate || dictation.hold != nil
  }

  /// Send in the dictation bar finalizes speech first, then sends once
  /// `canSend` holds (shared items or spoken words, loaded).
  var canSendWhileDictating: Bool {
    destination != nil && !isBusy && !isSaved
  }

  var canSend: Bool {
    canSendWhileDictating && !isLoading && hasContent && !dictation.isActive
  }

  var canContinue: Bool {
    canSendWhileDictating && !isLoading && store != nil && !dictation.isActive
  }

  var composedText: String {
    ShareComposition.text(message: message, shared: sharedText)
  }

  /// Chips: New Session, then pinned and recent sessions.
  var sessions: [ShareTargets.Session] { targets?.sessions ?? [] }
  var projects: [ShareTargets.Project] { targets?.newSessionProjects ?? [] }

  func setManualMessage(_ text: String) {
    message = text
    dictation.clearError()
  }

  /// A dictated message's words have landed: send it, once the shared items have loaded.
  private func dictationSendReady() {
    guard canSendWhileDictating, isHostActive else { return }
    if isLoading {
      sendsAfterLoading = true
    } else {
      onDictationSendReady?()
    }
  }

  /// The finger landed on the mic: recording starts held (`ShareDictationController`).
  func beginDictationPress() {
    guard canDictate else { return }
    if case .failed = phase { phase = .composing }
    dictation.pressBegan()
  }

  func sendFromDictation() {
    guard canSendWhileDictating else { return }
    dictation.send()
  }

  func choose(_ destination: Destination) {
    guard !isBusy, destination != self.destination else { return }
    self.destination = destination
    dictation.clearError()
    // What a failed try may have left on the server belongs to the old
    // destination; this one gets its own IDs.
    messageID = ShareSendRequest.newMessageID()
    newSessionID = ServerID.newSessionID()
    mayHaveReachedServer = false
    if case .failed = phase { phase = .composing }
  }

  func load(_ providers: [NSItemProvider]) async {
    defer {
      isLoading = false
      if sendsAfterLoading {
        sendsAfterLoading = false
        if !Task.isCancelled { onDictationSendReady?() }
      }
    }
    for provider in providers {
      switch await SharedItemLoader.load(
        provider,
        canAddImage: images.count < ShareHandoff.maximumImages,
        canAddFile: files.count < ShareHandoff.maximumFiles
      ) {
      case let .image(image?):
        images.append(SharedImage(id: UUID(), jpeg: image.jpeg, preview: image.preview))
      case .image(nil):
        skippedImageCount += 1
      case let .file(file?):
        files.append(file)
      case .file(nil):
        skippedFileCount += 1
      case let .text(text?):
        appendText(text)
      case .text(nil), nil:
        break
      }
    }
  }

  private func appendText(_ text: String) {
    // Safari shares a page as both its link and plain text, sometimes
    // differing only by tracking parameters such as `utm_campaign=safari_share_1`.
    ShareComposition.appendSharedText(text, to: &sharedText)
  }

  /// Removes this extension's temporary copies; a handoff has its own.
  func discardFiles() {
    sendsAfterLoading = false
    dictation.teardown()
    for file in files { ComposerFileStaging.discard(file.url) }
  }

  // MARK: Send

  /// Validates and commits `.sending` synchronously on `@MainActor` so direct
  /// Send from dictation transitions straight into `.sending` in the same frame.
  func beginSend() -> PreparedSend? {
    guard canSend, let targets, let destination else { return nil }
    dictation.clearError()
    let text = composedText
    guard let credentials,
          let request = ShareComposition.request(
            to: destination, messageID: messageID, newSessionID: newSessionID, text: text,
            images: images.map { .init(data: $0.jpeg, mime: SharedImageEncoder.mime) },
            files: files, callbackURL: credentials.callbackURL
          )
    else {
      phase = .failed(ShareComposition.problem(nil, serverName: serverName))
      return nil
    }
    phase = .sending
    return PreparedSend(
      targets: targets,
      destination: destination,
      server: credentials.server,
      request: request,
      text: text,
      imageCount: images.count,
      fileCount: files.count
    )
  }

  /// Executes a `PreparedSend`; on success, returns the session it went to.
  func performSend(_ prepared: PreparedSend) async -> (serverKey: String, sessionID: String, title: String)? {
    let started = ContinuousClock.now
    do throws(ShareSendFailure) {
      let sessionID = try await sender(prepared.server).send(prepared.request)
      // A fast send still shows the spinner for a beat before the checkmark.
      let remaining = ShareComposition.SendMotion.remainingSending(after: ContinuousClock.now - started)
      if remaining > .zero { try? await Task.sleep(for: remaining) }
      phase = .sent
      let title = if case .session = prepared.destination {
        prepared.destination.title
      } else {
        "New Session · \(prepared.destination.projectName)"
      }
      return (ShareConversation.serverKey(for: prepared.targets.serverID), sessionID, title)
    } catch {
      // Anything but a size refusal sent something: Send Later reuses the
      // IDs, which the server dedupes, so nothing lands twice.
      if error != .tooLarge { mayHaveReachedServer = true }
      phase = .failed(ShareComposition.problem(error, serverName: serverName))
      return nil
    }
  }

  // MARK: Hand to the app

  /// Send Later: the app sends it on its next return to the foreground.
  func sendLater() -> Bool {
    dictation.teardown()
    return save(.send)
  }

  /// Continue in OpenCode: the session's draft, opened in the app.
  func saveToContinue() -> Bool {
    guard canContinue, save(.openInComposer) else { return false }
    phase = .continuing
    return true
  }

  private func save(_ delivery: ShareHandoff.Delivery) -> Bool {
    guard let targets, let store, let destination else { return false }
    let handoff = ShareComposition.handoff(
      targets: targets, destination: destination, text: composedText,
      imageIDs: images.map(\.id), files: files, delivery: delivery,
      messageID: delivery == .send && mayHaveReachedServer ? messageID : nil,
      newSessionID: delivery == .send && mayHaveReachedServer ? newSessionID : nil
    )
    do {
      try store.save(handoff, images: images.map(\.jpeg), files: files.map(\.url))
      discardFiles()
      return true
    } catch {
      saveError = "Try again. If it keeps happening, free up some storage on this iPhone."
      return false
    }
  }
}