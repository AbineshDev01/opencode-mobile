import AVFoundation
import ComposableArchitecture
import SwiftUI
import UIKit

/// Camera scanner for the QR code printed by `opencode pair`.
///
/// AVFoundation rather than VisionKit's DataScannerViewController: this only
/// needs one symbology, and AVFoundation reports `isAvailable` honestly on the
/// simulator (DataScanner is simply unsupported there).
struct PairingScannerView: View {
  let onScanned: (String) -> Void
  let onCancel: () -> Void

  @Dependency(\.pasteboard) private var pasteboard
  @Environment(\.openURL) private var openURL
  @State private var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
  @State private var pasteFailed = false

  private var isAccessDenied: Bool {
    cameraAccess == .denied || cameraAccess == .restricted
  }

  var body: some View {
    NavigationStack {
      ZStack {
        Color.black.ignoresSafeArea()

        if !PairingScannerView.isCameraAvailable {
          // The simulator has no camera; pasting the pairing link is the
          // equivalent path (and a legitimate fallback on device too).
          fallback(
            symbol: "camera.metering.unknown",
            title: "No Camera Available",
            message: "Copy the link that `opencode pair --remote` prints on your computer, then paste it here."
          )
        } else if isAccessDenied {
          fallback(
            symbol: "camera.fill",
            title: "Camera Access Is Off",
            message: "Allow camera access in Settings to scan the QR code, or paste the link that `opencode pair --remote` prints.",
            settings: cameraAccess == .denied
          )
        } else {
          // The capture session is built once, when the scanner appears. Built
          // while the permission prompt is up, it never starts after Allow, so
          // wait for access before creating it.
          if cameraAccess == .authorized {
            QRCodeCamera(scansOnce: true, onScanned: onScanned)
              .ignoresSafeArea()
          }
          viewfinder
        }
      }
      .navigationTitle("Scan Pairing Code")
      .screenName("Scan Pairing Code")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { onCancel() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          if PairingScannerView.isCameraAvailable, !isAccessDenied {
            Button("Paste") { paste() }
          }
        }
      }
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .toolbarBackground(Color.black, for: .navigationBar)
      .alert("Nothing to Paste", isPresented: $pasteFailed) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("Your clipboard doesn’t have a pairing link. Copy the link that opencode pair --remote prints, then try again.")
      }
      .task {
        guard cameraAccess == .notDetermined, PairingScannerView.isCameraAvailable else { return }
        _ = await AVCaptureDevice.requestAccess(for: .video)
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
      }
    }
    .environment(\.colorScheme, .dark)
  }

  private var viewfinder: some View {
    VStack(spacing: 28) {
      Spacer()
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .strokeBorder(.white.opacity(0.9), lineWidth: 3)
        .frame(width: 250, height: 250)
        .accessibilityHidden(true)
      Spacer()
      VStack(spacing: 6) {
        Text("Point your camera at the QR code")
          .font(.headline)
        Text("Run \(Text("opencode pair --remote").font(.custom("BerkeleyMonoVariable-Regular", size: 15, relativeTo: .subheadline))) on your computer to show it.")
          .font(.subheadline)
          .foregroundStyle(.white.opacity(0.8))
      }
      .multilineTextAlignment(.center)
      .foregroundStyle(.white)
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .background(.black.opacity(0.6), in: .rect(cornerRadius: 18))
      .padding(.horizontal, 24)
      .padding(.bottom, 32)
    }
  }

  private func fallback(symbol: String, title: String, message: LocalizedStringKey, settings: Bool = false) -> some View {
    VStack(spacing: 16) {
      Image(systemName: symbol)
        .font(.largeTitle)
        .foregroundStyle(.white.opacity(0.75))
        .accessibilityHidden(true)
      Text(title)
        .font(.headline)
        .foregroundStyle(.white)
      Text(message)
        .font(.subheadline)
        .foregroundStyle(.white.opacity(0.75))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      VStack(spacing: 12) {
        if settings {
          Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
          } label: {
            Text("Open Settings").frame(maxWidth: .infinity)
          }
          .modifier(PasteButtonStyle(prominent: true))
        }
        Button { paste() } label: {
          Label("Paste Pairing Link", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
        }
        .modifier(PasteButtonStyle(prominent: !settings))
      }
      .padding(.top, 8)
    }
    .padding(32)
  }

  private func paste() {
    guard let text = pasteboard.string(),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      pasteFailed = true
      return
    }
    onScanned(text)
  }

  static var isCameraAvailable: Bool {
    AVCaptureDevice.default(for: .video) != nil
  }
}

private struct PasteButtonStyle: ViewModifier {
  let prominent: Bool

  func body(content: Content) -> some View {
    if prominent {
      content
        .foregroundStyle(.black)
        .openCodePrimaryButton()
        .tint(.white)
    } else {
      content.openCodeSecondaryButton()
    }
  }
}
