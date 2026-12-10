import AVFoundation
import ComposableArchitecture
import SwiftUI
import UIKit

/// The pairing camera's live permission: the system's answer for the camera,
/// and the prompt for it.
nonisolated extension PairingCameraClient: DependencyKey {
  static let liveValue = Self(
    access: { cameraAccess() },
    requestAccess: {
      #if DEBUG
      if let lab = LabCamera.access { return lab }
      #endif
      guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
      _ = await AVCaptureDevice.requestAccess(for: .video)
      return cameraAccess()
    }
  )

  /// `.unavailable` without a camera (the simulator); a status with no case
  /// here reads as denied.
  private static func cameraAccess() -> CameraAccess {
    #if DEBUG
    if let lab = LabCamera.access { return lab }
    #endif
    guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .notDetermined: return .notDetermined
    case .authorized: return .authorized
    case .denied: return .denied
    case .restricted: return .restricted
    @unknown default: return .denied
    }
  }
}

/// The scanner's backdrop: the camera, or the lab's still, under the design's
/// vignette.
struct ResonanceCameraFeed: View {
  let isRunning: Bool
  let onCode: (String) -> Void

  init(isRunning: Bool, onCode: @escaping (String) -> Void) {
    self.isRunning = isRunning
    self.onCode = onCode
  }

  var body: some View {
    ZStack {
      // `.feed`'s base under the camera (`#0b0b0c`).
      Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0c / 255)
      #if DEBUG
      if let image = LabCamera.image {
        // Bounded by the feed, so a still of another aspect fills it rather than growing it.
        Color.clear
          .overlay {
            Image(uiImage: image)
              .resizable()
              .scaledToFill()
          }
          .clipped()
      } else {
        camera
      }
      #else
      camera
      #endif
      vignette
    }
    .ignoresSafeArea()
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }

  private var camera: some View {
    OnboardingCameraPreview(isRunning: isRunning, onScanned: onCode)
  }

  /// `.feed::after`: `radial-gradient(120% 70% at 50% 46%, transparent 40%,
  /// rgba(0,0,0,.55) 100%)`. An elliptical gradient's radii are half its
  /// frame, so a frame of 2.4 × 1.4 screens has radii of 120% × 70% of the
  /// screen; centred 46% down, its 40% stop is the design's.
  private var vignette: some View {
    GeometryReader { proxy in
      EllipticalGradient(
        stops: [
          .init(color: .black.opacity(0), location: 0.4),
          .init(color: .black.opacity(0.55), location: 1),
        ],
        endRadiusFraction: 0.5
      )
      .frame(width: proxy.size.width * 2.4, height: proxy.size.height * 1.4)
      .position(x: proxy.size.width / 2, y: proxy.size.height * 0.46)
    }
  }
}

#if DEBUG
/// The lab's stand-in camera: the simulator has no camera, so
/// `OPENCODE_LAB_CAMERA` reaches the scanner's states through this file's real
/// code — `denied` or `restricted`, or the path of a still image for the feed.
nonisolated private enum LabCamera {
  static let value = ProcessInfo.processInfo.environment["OPENCODE_LAB_CAMERA"]
  /// The still, loaded once.
  static let image: UIImage? = value.flatMap { UIImage(contentsOfFile: $0) }

  /// The camera state the lab asks for, if it names one.
  static var access: CameraAccess? {
    switch value {
    case "denied": return .denied
    case "restricted": return .restricted
    default: return image == nil ? nil : .authorized
    }
  }
}
#endif
