#if !APP_STORE

import AVFAudio
import Foundation
import os
import Synchronization
import UIKit
import WebKit

// MARK: - Primary Direct AVAudioEngine Capture

nonisolated enum ShareDirectAudioCapture {
  private static let audioQueue = DispatchQueue(label: "ai.opencode.share.audio-session", qos: .userInitiated)
  /// Monotonic lease guarding `AVAudioSession.setActive(false)` so a stopping or cancelled
  /// run can never deactivate a newer recording's audio session.
  private static let activeLease = Mutex<Int>(0)
  private static let categoryOptions: AVAudioSession.CategoryOptions = [
    .mixWithOthers,
    .allowBluetoothA2DP,
    .defaultToSpeaker,
  ]

  struct StartAttempt: Sendable {
    var result: Result<Running, Error>
    var otherAudioAtStart: Bool
  }

  final class Running: @unchecked Sendable {
    private let lease: Int
    private let lock = NSLock()
    private var stopBlock: (() -> Void)?
    private var observers: [any NSObjectProtocol]

    init(lease: Int, observers: [any NSObjectProtocol], stopBlock: @escaping () -> Void) {
      self.lease = lease
      self.observers = observers
      self.stopBlock = stopBlock
    }

    deinit {
      stopNow()
    }

    func stopNow() {
      guard let (observers, stopBlock) = takeCleanup() else { return }
      let lease = lease
      observers.forEach(NotificationCenter.default.removeObserver)
      ShareDirectAudioCapture.audioQueue.async {
        stopBlock()
        ShareDirectAudioCapture.deactivateIfCurrent(lease: lease)
      }
    }

    func stop() async {
      guard let (observers, stopBlock) = takeCleanup() else { return }
      let lease = lease
      observers.forEach(NotificationCenter.default.removeObserver)
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        ShareDirectAudioCapture.audioQueue.async {
          stopBlock()
          ShareDirectAudioCapture.deactivateIfCurrent(lease: lease)
          continuation.resume()
        }
      }
    }

    private func takeCleanup() -> ([any NSObjectProtocol], () -> Void)? {
      lock.withLock {
        guard let stopBlock else { return nil }
        self.stopBlock = nil
        let currentObservers = observers
        observers = []
        return (currentObservers, stopBlock)
      }
    }
  }

  private static func claimLease() -> Int {
    activeLease.withLock { lease in
      lease &+= 1
      return lease
    }
  }

  private static func isCurrent(lease: Int) -> Bool {
    activeLease.withLock { $0 == lease }
  }

  private static func deactivateIfCurrent(lease: Int) {
    guard isCurrent(lease: lease) else { return }
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  static func start(
    into sink: ShareAudioStreamBuffer,
    levels: DictationLevels,
    streamingFloorBytes: Int,
    onFirstAudio: @escaping @Sendable () -> Void,
    onLowMemory: @escaping @Sendable () -> Void,
    onInterrupted: @escaping @Sendable () -> Void
  ) async -> StartAttempt {
    let lease = claimLease()
    return await withCheckedContinuation { continuation in
      audioQueue.async {
        guard !sink.isDiscarded, isCurrent(lease: lease) else {
          continuation.resume(returning: StartAttempt(
            result: .failure(CancellationError()),
            otherAudioAtStart: false
          ))
          return
        }
        let session = AVAudioSession.sharedInstance()
        let otherAudio = session.isOtherAudioPlaying
        do {
          if session.category != .playAndRecord || session.mode != .default || session.categoryOptions != categoryOptions {
            try session.setCategory(.playAndRecord, mode: .default, options: categoryOptions)
          }
          try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
          try session.setActive(true, options: [])
          if let available = session.availableInputs {
            let preferred = [AVAudioSession.Port.headsetMic, .usbAudio, .builtInMic]
              .compactMap { port in available.first(where: { $0.portType == port }) }
              .first
            if let preferred, session.preferredInput?.portType != preferred.portType {
              try? session.setPreferredInput(preferred)
            }
          }

          let engine = AVAudioEngine()
          let format = engine.inputNode.outputFormat(forBus: 0)
          guard format.sampleRate > 0, format.channelCount > 0 else {
            deactivateIfCurrent(lease: lease)
            continuation.resume(returning: StartAttempt(
              result: .failure(ShareDictationError.audioUnavailable),
              otherAudioAtStart: otherAudio
            ))
            return
          }

          let sawFirstBuffer = Atomic(false)
          let hitLowMemory = Atomic(false)
          engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard buffer.frameLength > 0, !sink.isDiscarded else { return }
            sink.append(buffer)
            levels.update(buffer)
            if !sawFirstBuffer.exchange(true, ordering: .relaxed) {
              onFirstAudio()
            }
            let available = os_proc_available_memory()
            if available > 0, available < streamingFloorBytes, !hitLowMemory.exchange(true, ordering: .relaxed) {
              onLowMemory()
            }
          }
          engine.prepare()
          do {
            try engine.start()
          } catch {
            engine.inputNode.removeTap(onBus: 0)
            deactivateIfCurrent(lease: lease)
            continuation.resume(returning: StartAttempt(result: .failure(error), otherAudioAtStart: otherAudio))
            return
          }

          let observers = [
            NotificationCenter.default.addObserver(
              forName: AVAudioSession.interruptionNotification,
              object: session,
              queue: nil
            ) { notification in
              let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
              if type != .ended { onInterrupted() }
            },
            NotificationCenter.default.addObserver(
              forName: .AVAudioEngineConfigurationChange,
              object: engine,
              queue: nil
            ) { _ in onInterrupted() },
            NotificationCenter.default.addObserver(
              forName: AVAudioSession.mediaServicesWereResetNotification,
              object: nil,
              queue: nil
            ) { _ in onInterrupted() },
          ]

          let running = Running(lease: lease, observers: observers) {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
          }
          if sink.isDiscarded || !isCurrent(lease: lease) {
            running.stopNow()
            continuation.resume(returning: StartAttempt(
              result: .failure(CancellationError()),
              otherAudioAtStart: otherAudio
            ))
            return
          }
          continuation.resume(returning: StartAttempt(result: .success(running), otherAudioAtStart: otherAudio))
        } catch {
          deactivateIfCurrent(lease: lease)
          continuation.resume(returning: StartAttempt(result: .failure(error), otherAudioAtStart: otherAudio))
        }
      }
    }
  }

  static func allowHapticsWhileRecording() -> Int {
    let lease = claimLease()
    audioQueue.async {
      guard isCurrent(lease: lease) else { return }
      try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
    }
    return lease
  }

  static func notifyOthersAfterWebCapture(lease: Int) {
    audioQueue.asyncAfter(deadline: .now() + 0.35) {
      deactivateIfCurrent(lease: lease)
    }
  }
}

// MARK: - Hidden WKWebView getUserMedia Fallback (Hex Extension Pattern)

@MainActor
final class ShareWebAudioCapture: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  enum Event {
    case pcm(AVAudioPCMBuffer)
    case failed(String)
    case processTerminated
  }

  private static let handlerName = "shareAudio"

  var onEvent: ((Event) -> Void)?
  private var webView: WKWebView?
  private var isLoaded = false
  private var startWhenLoaded = false
  private var sampleRate: Double = 16_000
  private var stopWaiter: CheckedContinuation<Void, Never>?

  init(host: UIView) {
    let configuration = WKWebViewConfiguration()
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
    webView = view
    super.init()
    configuration.userContentController.add(WeakScriptMessageHandler(self), name: Self.handlerName)
    view.navigationDelegate = self
    view.uiDelegate = self
    view.isUserInteractionEnabled = false
    view.accessibilityElementsHidden = true
    // Keep non-zero size and alpha so WebKit never suspends its AudioContext.
    view.alpha = 0.015
    host.insertSubview(view, at: 0)
    view.loadHTMLString(Self.pageHTML, baseURL: URL(string: "https://share.opencode.local/"))
  }

  func start() {
    guard isLoaded else {
      startWhenLoaded = true
      return
    }
    webView?.evaluateJavaScript("void ocShareStart()")
  }

  /// Flushes the final processor buffer (up to 200 ms) so the last spoken syllable lands,
  /// then tears down the `WKWebView` immediately so zero WebKit memory stays resident.
  func stopAndTearDown() async {
    startWhenLoaded = false
    if let webView, isLoaded, stopWaiter == nil {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        stopWaiter = continuation
        // Prefix `void` so the async JS function returns `undefined` instead of a Promise
        // (`WKError.javaScriptResultTypeIsUnsupported` would resume immediately).
        webView.evaluateJavaScript("void ocShareStop()") { [weak self] _, error in
          if error != nil {
            self?.resumeStopWaiter()
          }
        }
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(240))
          self?.resumeStopWaiter()
        }
      }
    }
    tearDown()
  }

  func tearDown() {
    onEvent = nil
    startWhenLoaded = false
    resumeStopWaiter()
    guard let view = webView else { return }
    webView = nil
    view.evaluateJavaScript("void ocShareAbort()", completionHandler: nil)
    view.stopLoading()
    view.navigationDelegate = nil
    view.uiDelegate = nil
    view.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
    view.removeFromSuperview()
  }

  private func resumeStopWaiter() {
    let waiter = stopWaiter
    stopWaiter = nil
    waiter?.resume()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    isLoaded = true
    if startWhenLoaded {
      startWhenLoaded = false
      start()
    }
  }

  func webView(
    _ webView: WKWebView,
    requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo,
    type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
  ) {
    decisionHandler(type == .microphone ? .grant : .deny)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    isLoaded = false
    resumeStopWaiter()
    onEvent?(.processTerminated)
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
    switch type {
    case "started":
      let rate = (body["rate"] as? Double) ?? 16_000
      sampleRate = rate > 0 ? rate : 16_000
    case "pcm":
      guard let encoded = body["data"] as? String, let data = Data(base64Encoded: encoded) else { return }
      let rate = (body["rate"] as? Double) ?? sampleRate
      let effectiveRate = rate > 0 ? rate : sampleRate
      if let pcmBuffer = ShareDictationPCM.makeInt16Buffer(from: data, sampleRate: effectiveRate) {
        onEvent?(.pcm(pcmBuffer))
      }
    case "stopped":
      resumeStopWaiter()
    case "error":
      resumeStopWaiter()
      onEvent?(.failed((body["message"] as? String) ?? "unknown"))
    default:
      break
    }
  }

  private static let pageHTML = """
  <!doctype html><meta charset="utf-8"><script>
  let ctx = null, stream = null, source = null, node = null;
  let running = false, generation = 0, revive = null, flushDone = null;
  let constraints = null, mutedAt = 0, reopening = false, nextReopen = 0, backoff = 1000;
  const post = (m) => webkit.messageHandlers.shareAudio.postMessage(m);
  const release = (s, c) => {
    if (s) s.getTracks().forEach((t) => t.stop());
    if (c) c.close().catch(() => {});
  };
  const audioBase = { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false };
  const activeTrack = () => stream && stream.getAudioTracks()[0];

  async function pickPreferredMic() {
    const inputs = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === "audioinput");
    const wired = inputs.find((d) => /headset|usb|wired/i.test(d.label));
    if (wired && wired.deviceId) return wired.deviceId;
    const builtIn = inputs.find((d) => /iphone|ipad|built-in/i.test(d.label));
    return builtIn && builtIn.deviceId ? builtIn.deviceId : null;
  }

  function bindTrack(t) {
    if (!t) return;
    t.onmute = () => { if (t === activeTrack()) mutedAt = Date.now(); };
  }

  function heal() {
    if (!running || !ctx) return;
    if (ctx.state !== "running") {
      if (ctx.state !== "closed") ctx.resume().catch(() => {});
      return;
    }
    const t = activeTrack();
    const ended = !t || t.readyState === "ended";
    if (!ended && !(t.muted && Date.now() - mutedAt >= 3000)) return;
    if (reopening || Date.now() < nextReopen) return;
    reopen();
  }

  async function reopen() {
    reopening = true;
    const token = generation;
    try {
      const s = await navigator.mediaDevices.getUserMedia(constraints || { audio: audioBase });
      if (token !== generation || !running) return release(s);
      const previous = stream;
      if (source) { try { source.disconnect(); } catch (e) { void e; } }
      stream = s;
      source = ctx.createMediaStreamSource(s);
      source.connect(node);
      bindTrack(activeTrack());
      mutedAt = Date.now();
      if (activeTrack() && !activeTrack().muted) backoff = 1000;
      release(previous);
    } catch (e) {
      void e;
    } finally {
      reopening = false;
      nextReopen = Date.now() + backoff;
      backoff = Math.min(8000, backoff * 2);
    }
  }

  async function ocShareStart() {
    if (running) return;
    running = true;
    const token = ++generation;
    const stale = () => token !== generation;
    let s = null, c = null;
    try {
      s = await navigator.mediaDevices.getUserMedia({ audio: audioBase });
      if (stale()) return release(s);
      const preferredId = await pickPreferredMic();
      if (stale()) return release(s);
      const initialTrack = s.getAudioTracks()[0];
      if (preferredId && initialTrack && initialTrack.getSettings().deviceId !== preferredId) {
        try {
          const preferred = await navigator.mediaDevices.getUserMedia({ audio: { ...audioBase, deviceId: { exact: preferredId } } });
          if (stale()) { release(preferred); return release(s); }
          s.getTracks().forEach((t) => t.stop());
          s = preferred;
        } catch (e) {
          void e;
        }
      }
      const chosenId = (s.getAudioTracks()[0] && s.getAudioTracks()[0].getSettings().deviceId) || null;
      try { c = new AudioContext({ sampleRate: 16000 }); } catch (e) { void e; c = new AudioContext(); }
      await c.resume();
      if (stale()) return release(s, c);

      stream = s;
      ctx = c;
      constraints = { audio: chosenId ? { ...audioBase, deviceId: { ideal: chosenId } } : audioBase };
      mutedAt = Date.now();
      bindTrack(activeTrack());
      source = ctx.createMediaStreamSource(stream);
      const frames = ctx.sampleRate <= 24000 ? 1024 : 2048;
      node = ctx.createScriptProcessor(frames, 1, 1);
      node.onaudioprocess = (event) => {
        if (!running && !flushDone) return;
        const input = event.inputBuffer.getChannelData(0);
        const pcm = new Int16Array(input.length);
        for (let i = 0; i < input.length; i++) {
          const sample = Math.max(-1, Math.min(1, input[i]));
          pcm[i] = sample < 0 ? sample * 0x8000 : sample * 0x7fff;
        }
        const bytes = new Uint8Array(pcm.buffer);
        let binary = "";
        for (let i = 0; i < bytes.length; i += 0x8000) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
        }
        post({ type: "pcm", data: btoa(binary), rate: ctx.sampleRate });
        if (flushDone) flushDone();
      };
      source.connect(node);
      node.connect(ctx.destination);
      revive = setInterval(heal, 250);
      post({ type: "started", rate: ctx.sampleRate });
    } catch (error) {
      if (stale()) return release(s, c);
      running = false;
      if (s !== stream) release(s, c);
      post({ type: "error", message: (error && (error.name + ": " + error.message)) || String(error) });
    }
  }

  async function ocShareStop() {
    generation++;
    const wasRunning = running;
    running = false;
    if (revive) { clearInterval(revive); revive = null; }
    if (flushDone) flushDone();
    if (wasRunning && node && ctx && ctx.state === "running") {
      await new Promise((resolve) => {
        const timer = setTimeout(() => flushDone && flushDone(), 180);
        flushDone = () => { clearTimeout(timer); flushDone = null; resolve(); };
      });
    }
    ocShareAbort();
    post({ type: "stopped" });
  }

  function ocShareAbort() {
    generation++;
    running = false;
    if (revive) { clearInterval(revive); revive = null; }
    if (flushDone) flushDone();
    try { if (node) node.disconnect(); if (source) source.disconnect(); } catch (e) { void e; }
    release(stream, ctx);
    ctx = stream = source = node = constraints = null;
  }
  </script>
  """
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?

  init(_ target: WKScriptMessageHandler) {
    self.target = target
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

#endif