import AVFoundation
import SwiftUI
import UIKit

/// Shared QR-code `AVCaptureSession` preview used by `PairingScannerView`,
/// `ResonanceCamera`, and `OnboardingPlaygroundView`.
struct QRCodeCamera: UIViewRepresentable {
  var isRunning = true
  var scansOnce = false
  let onScanned: (String) -> Void

  func makeUIView(context: Context) -> CameraView {
    let view = CameraView()
    view.scansOnce = scansOnce
    view.onScanned = onScanned
    view.setRunning(isRunning)
    return view
  }

  func updateUIView(_ view: CameraView, context: Context) {
    view.scansOnce = scansOnce
    view.onScanned = onScanned
    view.setRunning(isRunning)
  }

  static func dismantleUIView(_ view: CameraView, coordinator: ()) {
    view.setRunning(false)
  }

  final class CameraView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    var scansOnce = false
    var onScanned: ((String) -> Void)?
    private let capture = CaptureSession()
    private var isConfigured = false
    private var wantsRunning = false
    private var isSessionActive = false
    private var hasScanned = false
    private var preview: AVCaptureVideoPreviewLayer?

    /// `AVCaptureSession` is not Sendable, and start/stop must not block the main
    /// thread. Confining those calls to one serial queue keeps session control safe.
    nonisolated final class CaptureSession: @unchecked Sendable {
      let session = AVCaptureSession()
      private let queue = DispatchQueue(label: "ai.opencode.mobilecode.qr-camera")

      func start() {
        queue.async { if !self.session.isRunning { self.session.startRunning() } }
      }

      func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
      }
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .black
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setRunning(_ running: Bool) {
      guard running != wantsRunning else { return }
      wantsRunning = running
      syncSession()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      syncSession()
    }

    private func syncSession() {
      let shouldRun = wantsRunning && window != nil
      guard shouldRun != isSessionActive else { return }
      isSessionActive = shouldRun
      if shouldRun {
        configureIfNeeded()
        capture.start()
      } else {
        capture.stop()
      }
    }

    private func configureIfNeeded() {
      guard !isConfigured else { return }
      isConfigured = true
      let session = capture.session
      guard let device = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
      else { return }
      session.addInput(input)

      let output = AVCaptureMetadataOutput()
      guard session.canAddOutput(output) else { return }
      session.addOutput(output)
      output.setMetadataObjectsDelegate(self, queue: .main)
      output.metadataObjectTypes = [.qr]

      let layer = AVCaptureVideoPreviewLayer(session: session)
      layer.videoGravity = .resizeAspectFill
      layer.frame = bounds
      layer.matchInterfaceOrientation(of: self)
      self.layer.addSublayer(layer)
      preview = layer
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      preview?.frame = bounds
      preview?.matchInterfaceOrientation(of: self)
    }

    func metadataOutput(
      _: AVCaptureMetadataOutput,
      didOutput objects: [AVMetadataObject],
      from _: AVCaptureConnection
    ) {
      guard isSessionActive,
            !hasScanned,
            let text = objects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first?.stringValue
      else { return }
      if scansOnce { hasScanned = true }
      onScanned?(text)
    }
  }
}

extension AVCaptureVideoPreviewLayer {
  /// The connection starts at portrait (90°) and never turns on its own, so
  /// without this the feed shows sideways on an iPad in landscape.
  func matchInterfaceOrientation(of view: UIView) {
    let angle: CGFloat = switch view.window?.windowScene?.effectiveGeometry.interfaceOrientation {
    case .landscapeLeft: 180
    case .landscapeRight: 0
    case .portraitUpsideDown: 270
    default: 90
    }
    guard let connection, connection.isVideoRotationAngleSupported(angle) else { return }
    connection.videoRotationAngle = angle
  }
}