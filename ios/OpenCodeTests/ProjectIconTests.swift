import ComposableArchitecture
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import RuneSVGKit
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import OpenCode

struct ProjectIconTests {
  /// OC-578 (D-137 Lit Glass Edge): one shared bitmap per look, lit from the
  /// top, with an edge that fades toward the bottom.
  @Test @MainActor func tileLightingIsBrightAtTheTopAndShared() throws {
    let key = ProjectTileLighting.Key(side: 20, radius: 5.5, scale: 3, highlight: 0.3, edgeOpacity: 0.6)
    let image = try #require(ProjectTileLighting.image(key))
    #expect(ProjectTileLighting.image(key) === image)
    #expect(image.size == CGSize(width: 20, height: 20))
    #expect(image.scale == 3)
    let cg = try #require(image.cgImage)
    let alpha = { (x: Int, y: Int) -> UInt8 in
      var pixel = [UInt8](repeating: 0, count: 4)
      let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
      return pixel[3]
    }
    // Highlight: strong near the top, gone by the bottom.
    #expect(alpha(30, 6) > 30)
    #expect(alpha(30, 50) == 0)
    // Edge: brighter on the top row than the bottom row, both drawn.
    #expect(alpha(30, 0) > alpha(30, 59))
    #expect(alpha(30, 59) > 0)
    // Nothing to draw (Increase Contrast with Reduce Transparency): no bitmap.
    #expect(ProjectTileLighting.image(.init(side: 20, radius: 5.5, scale: 3, highlight: 0, edgeOpacity: 0)) == nil)
    // Verify crispEdges integer pixel snapping at @3x and @2x.
    #expect(DrawerListProjectTile.snappedCrispFrame(side: 20, scale: 3, gridSize: 16) == CGRect(x: 2, y: 2, width: 16, height: 16))
    #expect(DrawerListProjectTile.snappedCrispFrame(side: 20, scale: 2, gridSize: 16) == CGRect(x: 2, y: 2, width: 16, height: 16))
    #expect(DrawerListProjectTile.snappedCrispFrame(side: 24, scale: 3, gridSize: 16) == CGRect(x: 4, y: 4, width: 16, height: 16))
  }

  @Test func derivesDisplayNameAndDisambiguatedInitials() {
    // Explicit name wins over repository and canonical folder.
    #expect(
      ProjectMark.displayName(
        name: "Board",
        repository: "team-board",
        canonical: "/src/rewrite"
      ) == "Board"
    )
    // Repository name from git remote wins when no custom name is set (fixes HEX voice-control -> hex, PROBLEMS rewrite -> team-board).
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: "team-board",
        canonical: "/src/rewrite"
      ) == "team-board"
    )
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: "git@github.com:anomalyco/hex.git",
        canonical: "/Users/kit/code/open-source/voice-control"
      ) == "hex"
    )
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: "https://github.com/kitlangton/team-board.git",
        canonical: "/Users/kit/code/worktrees/team-board/rewrite"
      ) == "team-board"
    )
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: "ssh://git@gitlab.com/group/sub/tool.git/",
        canonical: "/src/checkout"
      ) == "tool"
    )
    // Known gaps (`file:` remotes, `host:path` without `user@`, or no remote) fall back to the folder basename.
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: "file:///tmp/repo.git",
        canonical: "/src/rewrite/"
      ) == "rewrite"
    )
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: "github.com:acme/team-board.git",
        canonical: "/src/rewrite/"
      ) == "rewrite"
    )
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: nil,
        canonical: "/src/rewrite/"
      ) == "rewrite"
    )
    #expect(
      ProjectMark.displayName(
        name: nil,
        repository: nil,
        canonical: "/Users/kit/code/open-source/scrawl"
      ) == "scrawl"
    )
    // User home folders display "Home" instead of raw Unix usernames when unnamed and without a repo.
    for home in ["/home/exedev", "/home/ubuntu/", "/Users/kit", "/root", "/var/root", "~", "C:\\Users\\kit"] {
      #expect(ProjectMark.displayName(name: nil, repository: nil, canonical: home) == "Home", "\(home)")
      #expect(OpenCodeProject.folder(home, among: []).name == "Home", "\(home)")
    }
    // Explicit names and git remotes still override "Home".
    #expect(ProjectMark.displayName(name: "Sandbox", repository: nil, canonical: "/home/exedev") == "Sandbox")
    #expect(ProjectMark.displayName(name: nil, repository: "dotfiles", canonical: "/home/exedev") == "dotfiles")
    // Shared/system account directories under /Users or /home keep their real names.
    for (path, expected) in [
      ("/Users/Shared", "Shared"),
      ("/Users/Guest", "Guest"),
      ("/home/public", "public"),
      ("C:\\Users\\Public", "Public"),
      ("C:\\Users\\Default", "Default"),
      ("C:\\Users\\All Users", "All Users"),
    ] {
      #expect(ProjectMark.displayName(name: nil, repository: nil, canonical: path) == expected, "\(path)")
      #expect(!OpenCodeProject.isUserHomeFolder(path), "\(path)")
    }
    // Bare filesystem roots stay literal rather than claiming to be "Home".
    #expect(ProjectMark.displayName(name: nil, repository: nil, canonical: "/") == "/")
    #expect(OpenCodeProject.folder("/", among: []).name == "/")
    #expect(ProjectMark.displayName(name: nil, repository: nil, canonical: "C:\\") == "C:")

    // Unlisted session rows in a home folder also resolve to "Home".
    let homeSession = OpenCodeSession(
      id: "ses_home", title: "Hi", projectID: "global", directory: "/home/exedev", updatedAt: .init(timeIntervalSince1970: 1)
    )
    #expect(OpenCodeProject.resolved(for: homeSession, in: []).name == "Home")

    // Org prefixes (`opencode-`, `anomaly-`) strip only when followed by a disambiguating suffix.
    #expect(ProjectMark.initial(for: "opencode") == "O")
    #expect(ProjectMark.initial(for: "OpenCode") == "O")
    #expect(ProjectMark.initial(for: "opencode-console") == "C")
    #expect(ProjectMark.initial(for: "OpenCode Console") == "C")
    #expect(ProjectMark.initial(for: "opencode-ios") == "I")
    #expect(ProjectMark.initial(for: "opencode-ios-sf-picks") == "I")
    #expect(ProjectMark.initial(for: "opencode-slack") == "S")
    #expect(ProjectMark.initial(for: "anomaly") == "A")
    #expect(ProjectMark.initial(for: "anomaly-ramp") == "R")
    #expect(ProjectMark.initial(for: "hex") == "H")
    #expect(ProjectMark.initial(for: "team-board") == "T")
    #expect(ProjectMark.initial(for: "knobs") == "K")
    #expect(ProjectMark.initial(for: "") == "?")
  }

  @Test func decodesProjectIconSchemaAndFollowsDesktopPrecedence() throws {
    // Current V2 schema, as served by /openapi.json and desktop beta.
    let discoveredJSON = Data(#"""
    {
      "url": "data:image/svg+xml;base64,PHN2Zy8+"
    }
    """#.utf8)
    let discovered = try JSONDecoder().decode(OpenCodeProjectIcon.self, from: discoveredJSON)
    #expect(discovered.url == "data:image/svg+xml;base64,PHN2Zy8+")
    #expect(discovered.resolvedSource == discovered.url)

    // Round-trip through Codable (as used by cachedHomeSnapshots).
    let encoded = try JSONEncoder().encode(discovered)
    let roundTripped = try JSONDecoder().decode(OpenCodeProjectIcon.self, from: encoded)
    #expect(roundTripped == discovered)
    #expect(roundTripped.resolvedSource == discovered.url)

    // Explicit color choice suppresses automatic URL and OpenCode icons.
    let colored = OpenCodeProjectIcon(
      url: "https://example.com/icon.png",
      color: "blue"
    )
    #expect(colored.resolvedSource == nil)
    #expect(ProjectMark.avatarSource(projectID: "012780c4098d08caa4ea8c479ed0a4690489f38d", icon: colored) == nil)

    // User override wins over color, the built-in OpenCode icon, and URL.
    let overridden = OpenCodeProjectIcon(
      url: "https://example.com/icon.png",
      override: "data:image/png;base64,iVBORw0KGgo=",
      color: "blue"
    )
    #expect(overridden.resolvedSource == "data:image/png;base64,iVBORw0KGgo=")
    #expect(ProjectMark.avatarSource(projectID: "012780c4098d08caa4ea8c479ed0a4690489f38d", icon: overridden) == "data:image/png;base64,iVBORw0KGgo=")

    // Built-in OpenCode project IDs win over URL when not overridden or colored.
    for openCodeID in [
      "012780c4098d08caa4ea8c479ed0a4690489f38d",
      "476fbfe6befa9e63ddd7f9ae71655999a0104256",
      "4b0ea68d7af9a6031a7ffda7ad66e0cb83315750",
    ] {
      #expect(ProjectMark.avatarSource(projectID: openCodeID, icon: nil) == "https://opencode.ai/favicon.svg")
      #expect(ProjectMark.avatarSource(projectID: openCodeID, icon: discovered) == "https://opencode.ai/favicon.svg")
    }

    // The superseded discovery proposal must not override the shipped URL or hit a nonexistent route.
    let obsolete = Data(#"{"url":"data:current","discovered":{"url":"/api/project/abc/icon?v=1"}}"#.utf8)
    let current = try JSONDecoder().decode(OpenCodeProjectIcon.self, from: obsolete)
    #expect(ProjectMark.avatarSource(projectID: "abc", icon: current) == "data:current")
  }

  @Test func decodesProjectUpdatedStreamFrame() throws {
    let frame = Data(#"""
    {"type":"project.updated","data":{"id":"prj_hex","canonical":"/Users/kit/code/open-source/voice-control","vcs":"git","repository":"hex","icon":{"url":"data:image/svg+xml;base64,PHN2Zy8+"},"time":{"created":1,"updated":2,"active":3},"sandboxes":[]}}
    """#.utf8)
    let event = try OpenCodeClient.decodeStreamFrame(frame, decoder: JSONDecoder())
    #expect(
      event == .projectUpdated(
        OpenCodeProject(
          id: "prj_hex",
          name: "hex",
          directory: "/Users/kit/code/open-source/voice-control",
          repository: "hex",
          icon: OpenCodeProjectIcon(
            url: "data:image/svg+xml;base64,PHN2Zy8+"
          )
        )
      )
    )
  }

  @MainActor
  @Test func homeFeatureAppliesProjectUpdatedEvent() async {
    let server = OpenCodeServer(url: "https://box.example.com:4096", username: "opencode", password: "secret")
    let initialProject = OpenCodeProject(id: "prj_1", name: "voice-control", directory: "/code/voice-control")
    let session = OpenCodeSession(
      id: "ses_1",
      title: "Fix audio route",
      projectID: "prj_1",
      directory: "/code/voice-control",
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let store = TestStore(
      initialState: HomeFeature.State(
        server: server,
        snapshot: OpenCodeHomeSnapshot(
          projects: [initialProject],
          sessions: [session],
          activeSessionIDs: []
        )
      )
    ) {
      HomeFeature()
    }

    let updatedProject = OpenCodeProject(
      id: "prj_1",
      name: "hex",
      directory: "/code/voice-control",
      repository: "hex",
      icon: OpenCodeProjectIcon(url: "data:image/svg+xml;base64,PHN2Zy8+")
    )
    await store.send(.serverEvent(.projectUpdated(updatedProject))) {
      $0.projects = [updatedProject]
      $0.sessionDetail?.projects = [updatedProject]
      $0.sessionDetail?.draftProject = updatedProject
      $0.$cachedHomeSnapshots.withLock {
        $0[server.persistenceID] = CachedHomeSnapshot(
          serverID: server.persistenceID,
          snapshot: OpenCodeHomeSnapshot(
            projects: [updatedProject],
            sessions: [session],
            activeSessionIDs: []
          ),
          capturedAt: Date(timeIntervalSince1970: 0)
        )
      }
    }
  }

  @Test func rasterizesSVGAndClassifiesFullBleedAndTransparentGlyphs() {
    // 1. Full-bleed OpenCode SVG -> `.fullBleed`.
    let openCodeSVG = """
    data:image/svg+xml;utf8,<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
    <rect width="512" height="512" fill="#131010"/>
    <path d="M320 224V352H192V224H320Z" fill="#5A5858"/>
    <path fill-rule="evenodd" clip-rule="evenodd" d="M384 416H128V96H384V416ZM320 160H192V352H320V160Z" fill="white"/>
    </svg>
    """
    let fullBleed = ProjectIcon(dataURL: openCodeSVG)
    #expect(fullBleed != nil)
    #expect(fullBleed?.backing == .fullBleed)
    #expect(fullBleed?.image.cgImage?.width == ProjectIcon.maximumPixels)

    // 2. Transparent light glyph with offset viewBox (`opencode-ios` logo) -> `.paddedDark`.
    let transparentLightSVG = """
    data:image/svg+xml;utf8,<svg width="820" height="820" viewBox="46 46 420 420" fill="none" xmlns="http://www.w3.org/2000/svg">
    <path d="M320 224V352H192V224H320Z" fill="#5A5858"/>
    <path fill-rule="evenodd" clip-rule="evenodd" d="M384 416H128V96H384V416ZM320 160H192V352H320V160Z" fill="white"/>
    </svg>
    """
    let paddedDark = ProjectIcon(dataURL: transparentLightSVG)
    #expect(paddedDark != nil)
    #expect(paddedDark?.backing == .paddedDark)

    // 3. Transparent dark glyph -> `.paddedLight`.
    let transparentDarkSVG = """
    data:image/svg+xml;utf8,<svg viewBox="0 0 64 64" fill="none" xmlns="http://www.w3.org/2000/svg">
    <path fill-rule="evenodd" clip-rule="evenodd" d="M48 52H16V12H48V52ZM40 20H24V44H40V20Z" fill="#111111"/>
    </svg>
    """
    let paddedLight = ProjectIcon(dataURL: transparentDarkSVG)
    #expect(paddedLight != nil)
    #expect(paddedLight?.backing == .paddedLight)

    // 4. Flat single-color or empty image is rejected so the fallback initial renders instead.
    let flatSVG = """
    data:image/svg+xml;utf8,<svg viewBox="0 0 32 32" xmlns="http://www.w3.org/2000/svg"><rect width="32" height="32" fill="#111111"/></svg>
    """
    #expect(ProjectIcon(dataURL: flatSVG) == nil)
    #expect(ProjectIcon(data: Data("not an image".utf8)) == nil)

    // 5. Non-finite or huge SVG numbers and oversized radii never trap.
    let extremeSVG = """
    data:image/svg+xml;utf8,<svg viewBox="0 0 64 64" xmlns="http://www.w3.org/2000/svg">
    <rect x="0" y="0" width="64" height="64" rx="999999" ry="1e999" fill="#0b0c0e"/>
    <circle cx="1e999" cy="NaN" r="1e999" fill="#ffffff"/>
    <path d="M 16 16 L 48 16 L 1e999 48 L 48 48 Z" stroke="#ffffff" stroke-width="6"/>
    </svg>
    """
    _ = ProjectIcon(dataURL: extremeSVG)

    // 6. Raster images larger than maximumPixels are always thumbnailed to maximumPixels,
    // and dimensions > 4096 are rejected without full-decoding.
    let renderer256 = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256))
    let png256 = renderer256.pngData { ctx in
      UIColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1).setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
      UIColor.white.setFill()
      ctx.fill(CGRect(x: 64, y: 64, width: 128, height: 128))
    }
    let thumbnailed = ProjectIcon(data: png256)
    #expect(thumbnailed != nil)
    #expect(thumbnailed?.image.cgImage?.width == ProjectIcon.maximumPixels)
    #expect(thumbnailed?.image.cgImage?.height == ProjectIcon.maximumPixels)

    // Patch PNG IHDR width/height (bytes 16..23) to 8192×8192 (> maximumSourceDimension 4096).
    var oversizedPNG = png256
    if oversizedPNG.count >= 24 {
      let bigDim: [UInt8] = [0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x20, 0x00]
      oversizedPNG.replaceSubrange(16..<24, with: bigDim)
      #expect(ProjectIcon(data: oversizedPNG) == nil)
    }
  }

  @Test func composerWrapperRendersItsLayerAndBackground() throws {
    // Exact layer and wrapper shape emitted for opencode-ios by core PR #57671.
    let layer = """
    <svg width="820" height="820" viewBox="46 46 420 420" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M320 224V352H192V224H320Z" fill="#5A5858"/><path fill-rule="evenodd" clip-rule="evenodd" d="M384 416H128V96H384V416ZM320 160H192V352H320V160Z" fill="white"/></svg>
    """
    let source = "data:image/svg+xml;base64," + Data(layer.utf8).base64EncodedString()
    for background in [
      #"<rect width="128" height="128" rx="28" fill="color(display-p3 0.075 0.063 0.063 / 1)"/>"#,
      #"<defs><linearGradient id="bg" x2="0" y2="1"><stop offset="0" stop-color="color(srgb 1 0 0 / 1)"/><stop offset="1" stop-color="color(srgb 0 0 1 / 1)"/></linearGradient></defs><rect width="128" height="128" rx="28" fill="url(#bg)"/>"#,
    ] {
      let data = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 128 128\">\(background)<image width=\"128\" height=\"128\" href=\"\(source)\"/></svg>".utf8)
      let rendered = try #require(RuneSVGEngine.rasterize(data: data, maxSide: 96))
      let image = rendered.cgImage
      #expect(image.colorSpace?.name == CGColorSpace.displayP3)
      let bytes = try #require(image.dataProvider?.data)
      let pixels = [UInt8](bytes as Data)
      // The white logo must survive, not just its flat or gradient backdrop.
      let whitePixels = stride(from: 0, to: pixels.count, by: 4).filter {
        pixels[$0] > 240 && pixels[$0 + 1] > 240 && pixels[$0 + 2] > 240
      }.count
      #expect(whitePixels > 500)
      if background.contains("linearGradient") {
        // Mid-edge samples outside the logo prove both gradient stops are applied.
        let top = 4 * (2 * 96 + 48)
        let bottom = 4 * (93 * 96 + 48)
        #expect(pixels[top] > pixels[top + 2])
        #expect(pixels[bottom + 2] > pixels[bottom])
      }
      #expect(ProjectIcon(data: data) != nil)
    }
  }

  @Test func embeddedImagesStayLocalAndBounded() throws {
    func wrapper(_ source: String) -> Data {
      Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 128 128\"><image width=\"128\" height=\"128\" href=\"\(source)\"/></svg>".utf8)
    }
    for source in ["https://example.com/logo.svg", "file:///etc/passwd", "data:image/svg+xml;base64,invalid"] {
      #expect(RuneSVGEngine.rasterize(data: wrapper(source), maxSide: 96) == nil)
    }
    var data = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128"><rect width="64" height="128" fill="white"/></svg>"#.utf8)
    for _ in 0..<3 {
      data = wrapper("data:image/svg+xml;base64," + data.base64EncodedString())
    }
    #expect(RuneSVGEngine.rasterize(data: data, maxSide: 96) == nil)

    // An asymmetric embedded bitmap catches a vertically flipped <image> and preserves Display P3.
    let png = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { context in
      UIColor.red.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
      UIColor.blue.setFill()
      context.fill(CGRect(x: 0, y: 16, width: 32, height: 16))
    }
    let rendered = try #require(RuneSVGEngine.rasterize(data: wrapper("data:image/png;base64," + png.base64EncodedString()), maxSide: 96))
    // A supported ImageIO format outside the SVG allowlist must still be rejected,
    // even when the data URI falsely advertises PNG.
    let tiff = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(tiff, UTType.tiff.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(UIImage(data: png)?.cgImage), nil)
    #expect(CGImageDestinationFinalize(destination))
    #expect(RuneSVGEngine.rasterize(data: wrapper("data:image/png;base64," + (tiff as Data).base64EncodedString()), maxSide: 96) == nil)
    let pixels = [UInt8](try #require(rendered.cgImage.dataProvider?.data) as Data)
    // sRGB red maps to Display P3 ~(234, 51, 35); sRGB blue maps to Display P3 ~(0, 0, 245).
    #expect(pixels[4 * (10 * 96 + 48)] > 220)
    #expect(pixels[4 * (10 * 96 + 48) + 2] < 60)
    #expect(pixels[4 * (85 * 96 + 48) + 2] > 230)
    #expect(pixels[4 * (85 * 96 + 48)] < 40)
  }

  @Test func serverDataURLsCacheLocallyAndRefreshWhenContentChanges() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fetches = LockIsolated(0)
    let loader = ProjectIconLoader(fetch: { _, _, _ in
      fetches.withValue { $0 += 1 }
      throw URLError(.notConnectedToInternet)
    }, directory: directory, isConstrained: { true })
    let client = ProjectIconClient(loader: loader)
    let server = OpenCodeServer(url: "https://example.com", username: "opencode", password: "")
    let old = OpenCodeProject(id: "p", name: "Project", directory: "/code", icon: .init(url: Self.cachedSVG))
    let request = try #require(old.iconRequest(on: server))
    let loaded = await client.load(request)
    #expect(loaded.icon != nil)
    #expect(client.cached(request) == loaded)
    let cold = ProjectIconLoader(fetch: { _, _, _ in
      fetches.withValue { $0 += 1 }
      throw URLError(.notConnectedToInternet)
    }, directory: directory)
    #expect(await cold.load(request) == loaded)
    var changed = old
    let markup = String(decoding: try #require(ProjectIcon.decodeDataURL(Self.cachedSVG)), as: UTF8.self)
    changed.icon?.url = "data:image/svg+xml;base64," + Data(markup.replacingOccurrences(of: "white", with: "#00ff00").utf8).base64EncodedString()
    let next = try #require(changed.iconRequest(on: server))
    #expect(next.cacheKey != request.cacheKey)
    #expect(await client.load(next) != loaded)
    #expect(fetches.value == 0)
  }

  private static let cachedSVG = "data:image/svg+xml;base64," + Data(##"<svg viewBox="0 0 64 64"><rect width="64" height="64" fill="#111111"/><rect x="16" y="16" width="32" height="32" fill="white"/></svg>"##.utf8).base64EncodedString()

  @Test func loaderCachesOnDiskCoalescesAndRespectsLowDataMode() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(component: "project-icons-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }

    let svgBytes = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
      <rect width="64" height="64" rx="14" fill="#0b0c0e"/>
      <path d="M17 16v32M47 16v32M17 32h30" fill="none" stroke="#f2f2ef" stroke-width="6" stroke-linecap="round"/>
    </svg>
    """.utf8)

    let server = OpenCodeServer(
      url: "https://studio.tail.ts.net:4096",
      username: "opencode",
      password: "secret-password",
      headers: [.init(name: "CF-Access-Client-Id", value: "id-1")]
    )
    let request = ProjectIconRequest(
      server: server,
      projectID: "prj_hex",
      source: "/assets/hex.svg?v=hash1"
    )

    let fetchCount = LockIsolated(0)
    let constrained = LockIsolated(true)
    let capturedAuth = LockIsolated<String?>(nil)
    let capturedHeader = LockIsolated<String?>(nil)

    let loader = ProjectIconLoader(
      fetch: { urlRequest, _, isServerRoute in
        fetchCount.withValue { $0 += 1 }
        capturedAuth.setValue(urlRequest.value(forHTTPHeaderField: "Authorization"))
        capturedHeader.setValue(urlRequest.value(forHTTPHeaderField: "CF-Access-Client-Id"))
        #expect(isServerRoute)
        try await Task.sleep(for: .milliseconds(20))
        let response = HTTPURLResponse(
          url: urlRequest.url!,
          statusCode: 200,
          httpVersion: nil,
          headerFields: ["Content-Type": "image/svg+xml"]
        )!
        return (svgBytes, response)
      },
      directory: directory,
      now: { Date(timeIntervalSince1970: 1_700_000_000) },
      isConstrained: { constrained.value }
    )

    // Under Low Data Mode, network fetches defer without hitting the network or caching `.missing`.
    let deferredResult = await loader.load(request)
    #expect(deferredResult == .deferred)
    #expect(fetchCount.value == 0)
    #expect(loader.cached(request) == nil)

    // Once unconstrained, concurrent loads coalesce into one authenticated server request.
    constrained.setValue(false)
    async let first = loader.load(request)
    async let second = loader.load(request)
    let (r1, r2) = await (first, second)
    #expect(r1.icon != nil)
    #expect(r1 == r2)
    #expect(fetchCount.value == 1)
    #expect(capturedAuth.value != nil)
    #expect(capturedHeader.value == "id-1")
    #expect(loader.cached(request)?.icon != nil)

    // A fresh loader over the same disk directory reads from disk without fetching again.
    let coldLoader = ProjectIconLoader(
      fetch: { _, _, _ in
        fetchCount.withValue { $0 += 1 }
        throw URLError(.notConnectedToInternet)
      },
      directory: directory,
      now: { Date(timeIntervalSince1970: 1_700_000_100) }
    )
    let fromDisk = await coldLoader.load(request)
    #expect(fromDisk == r1)
    #expect(fetchCount.value == 1)

    // External URLs never receive the server's Authorization or custom headers,
    // and scheme-relative `//host` URLs are rejected outright.
    let externalBuilt = ProjectIconLoader.buildURLRequest(
      for: "https://opencode.ai/favicon.svg",
      server: server
    )
    #expect(externalBuilt?.isServerRoute == false)
    #expect(externalBuilt?.request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(externalBuilt?.request.value(forHTTPHeaderField: "CF-Access-Client-Id") == nil)

    #expect(ProjectIconLoader.buildURLRequest(for: "//evil.example.com/icon.svg", server: server) == nil)
    let schemeRelativeReq = ProjectIconRequest(server: server, projectID: "prj_1", source: "//evil.example.com/icon.svg?v=1")
    #expect(!schemeRelativeReq.isVersioned)
    #expect(schemeRelativeReq.resolvedURLString == "//evil.example.com/icon.svg?v=1")

    // Cached `.missing` (e.g. 404) is returned synchronously by `cached(_:)` so
    // `DrawerListProjectTile` does not spawn an async load on every appear.
    let missingLoader = ProjectIconLoader(
      fetch: { urlRequest, _, _ in
        fetchCount.withValue { $0 += 1 }
        let response = HTTPURLResponse(url: urlRequest.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
        return (Data(), response)
      },
      directory: directory,
      now: { Date(timeIntervalSince1970: 1_700_000_150) }
    )
    let missingRequest = ProjectIconRequest(server: server, projectID: "prj_404", source: "/assets/missing.svg?v=none")
    let before404 = fetchCount.value
    let loadedMissing = await missingLoader.load(missingRequest)
    #expect(loadedMissing == .missing)
    #expect(fetchCount.value == before404 + 1)
    #expect(missingLoader.cached(missingRequest) == .missing)

    // Built-in OpenCode project IDs resolve without network access even when constrained.
    constrained.setValue(true)
    let beforeOpenCode = fetchCount.value
    let openCodeRequest = OpenCodeProject(
      id: "012780c4098d08caa4ea8c479ed0a4690489f38d",
      name: "opencode",
      directory: "/code/opencode"
    ).iconRequest(on: server)!
    let openCodeResult = await loader.load(openCodeRequest)
    #expect(openCodeResult.icon != nil)
    #expect(fetchCount.value == beforeOpenCode)

    // Unversioned image URLs (`private, no-cache` + `ETag`) send `If-None-Match` and reuse on 304.
    constrained.setValue(false)
    let ifNoneMatch = LockIsolated<String?>(nil)
    let unversionedCalls = LockIsolated(0)
    let etagLoader = ProjectIconLoader(
      fetch: { urlRequest, _, _ in
        let call = unversionedCalls.withValue {
          $0 += 1
          return $0
        }
        ifNoneMatch.setValue(urlRequest.value(forHTTPHeaderField: "If-None-Match"))
        if call == 1 {
          let response = HTTPURLResponse(
            url: urlRequest.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: [
              "Content-Type": "image/svg+xml",
              "ETag": "\"etag-v1\"",
              "Cache-Control": "private, no-cache",
            ]
          )!
          return (svgBytes, response)
        } else {
          let response = HTTPURLResponse(
            url: urlRequest.url!,
            statusCode: 304,
            httpVersion: nil,
            headerFields: [
              "ETag": "\"etag-v1\"",
              "Cache-Control": "private, no-cache",
            ]
          )!
          return (Data(), response)
        }
      },
      directory: directory,
      now: { Date(timeIntervalSince1970: 1_700_000_200) }
    )
    let unversionedRequest = ProjectIconRequest(
      server: server,
      projectID: "prj_unversioned",
      source: "/assets/unversioned.svg"
    )
    let firstUnversioned = await etagLoader.load(unversionedRequest)
    #expect(firstUnversioned.icon != nil)
    #expect(ifNoneMatch.value == nil)
    let secondUnversioned = await etagLoader.load(unversionedRequest)
    #expect(secondUnversioned == firstUnversioned)
    #expect(ifNoneMatch.value == "\"etag-v1\"")
    #expect(unversionedCalls.value == 2)
  }

  // MARK: - Live Corpus, Display P3, Media Queries, Gutter Crop & Security

  private static let corpusDataURIs: [String: String] = [
    "droplet": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMDI0IDEwMjQiPjxyZWN0IHdpZHRoPSIxMDI0IiBoZWlnaHQ9IjEwMjQiIHJ4PSIyMjQiIGZpbGw9IiMwZTBlMGUiLz48ZyB0cmFuc2Zvcm09InRyYW5zbGF0ZSg1MTIgNDg4KSBzY2FsZSgxLjUpIHRyYW5zbGF0ZSgtNTEyIC01MTMpIj48cGF0aCBkPSJNIDQ5NC43NSAzMDcuMzcgQSAyMC4wIDIwLjAgMCAwIDEgNTI5LjI1IDMwNy4zNyBMIDY0OC4yNCA1MDkuOTkgQSAxNTguMCAxNTguMCAwIDEgMSAzNzUuNzYgNTA5Ljk5IFoiIGZpbGw9IiNkYzFmM2EiLz48L2c+PC9zdmc+Cg==",
    "hexagon": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCA2NCA2NCI+CiAgPHJlY3Qgd2lkdGg9IjY0IiBoZWlnaHQ9IjY0IiByeD0iMTQiIGZpbGw9IiMwYjBjMGUiLz4KICA8ZyB0cmFuc2Zvcm09InRyYW5zbGF0ZSgzMiAzMikgc2NhbGUoMC43NikgdHJhbnNsYXRlKC0zMiAtMzIpIiBmaWxsPSJub25lIiBzdHJva2U9IiNmMmYyZWYiIHN0cm9rZS13aWR0aD0iNSIgc3Ryb2tlLWxpbmVjYXA9InJvdW5kIiBzdHJva2UtbGluZWpvaW49InJvdW5kIj4KICAgIDxwYXRoIGQ9Ik0zMiA0IDU3IDE4LjV2MjdMMzIgNjAgNyA0NS41di0yN1oiLz4KICAgIDxwYXRoIGQ9Ik0zMiAxNSA0OCAyNC4yNXYxNS41TDMyIDQ5bC0xNi05LjI1di0xNS41WiIvPgogICAgPHBhdGggZD0ibTMyIDI0IDcuNSA0LjI1djguNUwzMiA0MWwtNy41LTQuMjV2LTguNVoiIGZpbGw9IiNmMmYyZWYiIHN0cm9rZT0ibm9uZSIvPgogIDwvZz4KPC9zdmc+Cg==",
    "progressArc": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCA1MTIgNTEyIj48cmVjdCB3aWR0aD0iNTEyIiBoZWlnaHQ9IjUxMiIgZmlsbD0iIzAwMCIvPjxjaXJjbGUgY3g9IjI1NiIgY3k9IjI1NiIgcj0iMTUwIiBmaWxsPSJub25lIiBzdHJva2U9IiMyYzJjMmMiIHN0cm9rZS13aWR0aD0iNTIiLz48cGF0aCBkPSJNMjU2IDEwNkExNTAgMTUwIDAgMSAxIDEwNiAyNTYiIGZpbGw9Im5vbmUiIHN0cm9rZT0iIzg0YmQ5MCIgc3Ryb2tlLXdpZHRoPSI1MiIgc3Ryb2tlLWxpbmVjYXA9InJvdW5kIi8+PC9zdmc+Cg==",
    "potraceMark": "data:image/svg+xml;base64,PD94bWwgdmVyc2lvbj0iMS4wIiBzdGFuZGFsb25lPSJubyI/Pgo8IURPQ1RZUEUgc3ZnIFBVQkxJQyAiLS8vVzNDLy9EVEQgU1ZHIDIwMDEwOTA0Ly9FTiIKICJodHRwOi8vd3d3LnczLm9yZy9UUi8yMDAxL1JFQy1TVkctMjAwMTA5MDQvRFREL3N2ZzEwLmR0ZCI+CjxzdmcgdmVyc2lvbj0iMS4wIiB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciCiB3aWR0aD0iMTAyNC4wMDAwMDBwdCIgaGVpZ2h0PSIxMDI0LjAwMDAwMHB0IiB2aWV3Qm94PSIwIDAgMTAyNC4wMDAwMDAgMTAyNC4wMDAwMDAiCiBwcmVzZXJ2ZUFzcGVjdFJhdGlvPSJ4TWlkWU1pZCBtZWV0Ij4KPG1ldGFkYXRhPgpDcmVhdGVkIGJ5IHBvdHJhY2UgMS4xNiwgd3JpdHRlbiBieSBQZXRlciBTZWxpbmdlciAyMDAxLTIwMTkKPC9tZXRhZGF0YT4KPGcgdHJhbnNmb3JtPSJ0cmFuc2xhdGUoMC4wMDAwMDAsMTAyNC4wMDAwMDApIHNjYWxlKDAuMTAwMDAwLC0wLjEwMDAwMCkiCmZpbGw9IiMwMDAwMDAiIHN0cm9rZT0ibm9uZSI+CjxwYXRoIGQ9Ik03NjkwIDg0MDggYy0zNiAtNiAtNjcgLTE0IC03MCAtMTcgLTMgLTQgLTk3IC0yMCAtMjEwIC0zNSAtMTEzIC0xNQotMjEzIC0zMSAtMjIyIC0zNyAtMTAgLTUgLTIzIC05IC0zMCAtMTAgbC0xMyAwIC0xMzUgLTE2MSBjLTc0IC04OCAtMTQ1IC0xNzEKLTE1NyAtMTg0IC0xMyAtMTQgLTIzIC0yOSAtMjMgLTMzIDAgLTUgLTE1IC0yMiAtMzMgLTM4IC0xOCAtMTYgLTM2IC0zNiAtMzkKLTQ0IC02IC0xMyAtMTg5IC0yMzQgLTI0MiAtMjkyIC0xNCAtMTYgLTI2IC0zMiAtMjYgLTM2IDAgLTUgLTcgLTE0IC0xNSAtMjEKLTI1IC0yMSAtMjE1IC0yNDkgLTIxNSAtMjU4IDAgLTQgLTEzIC0xOCAtMzAgLTMwIGwtMzAgLTIzIDAgLTE0IDAgLTE0IC0zMAotMjMgYy0xNiAtMTIgLTMwIC0yNiAtMzAgLTMwIDAgLTUgLTUyIC02OSAtMTE1IC0xNDMgLTYzIC03NCAtMTE1IC0xMzYgLTExNQotMTM5IDAgLTMgLTEyIC0xNyAtMjYgLTMzIC01NSAtNjAgLTMwNiAtMzU5IC0zMTEgLTM3MCAtMyAtNyAtMTYgLTI1IC0yOSAtNDAKLTQxIC00OCAtMTA2IC0xMjYgLTE4OSAtMjI2IGwtODAgLTk2IC0yMSAwIGMtMjYgLTEgLTE2MiAyNyAtMTg5IDM5IC0xMSA1Ci02NyAxOSAtMTI1IDMxIC01OCAxMiAtMTA5IDI1IC0xMTUgMjkgLTUgNCAtNzAgMjAgLTE0NCAzNSAtNzMgMTQgLTE0MSAzMAotMTUwIDM1IC05IDUgLTcwIDIxIC0xMzYgMzUgLTY2IDE0IC0xMjkgMzAgLTE0MCAzNSAtMTEgNSAtNDUgMTQgLTc1IDE5IGwtNTUKOSAtNCAtMTEgYy0yIC02IC0yMyAtMzEgLTQ3IC01NiAtODEgLTg1IC00NDQgLTQ5MCAtNDQ0IC00OTUgMCAtMyAtMjcgLTM0Ci02MCAtNjggLTkyIC05NyAtMTIwIC0xMjkgLTEyMCAtMTM2IDAgLTQgLTI2IC0zMiAtNTcgLTY0IGwtNTcgLTU4IDM0IC0zNQpjMTkgLTE5IDM3IC0zNSA0MSAtMzUgNCAwIDI4IC0yMCA1MyAtNDUgMjYgLTI1IDQ5IC00NSA1MiAtNDUgNSAwIDExOSAtMTAyCjMyMCAtMjg3IDU2IC01MSAxMDQgLTkzIDEwNyAtOTMgMyAwIDI5IC0yNSA1OCAtNTUgMjggLTMwIDU3IC01NSA2MiAtNTUgNiAwCjI5IC0xOCA1MSAtNDAgMjMgLTIyIDk3IC05MCAxNjYgLTE1MiA2OSAtNjEgMTcxIC0xNTMgMjI2IC0yMDQgNTYgLTUyIDEwNAotOTQgMTA4IC05NCA0IDAgMzAgLTI1IDU5IC01NSAyOCAtMzAgNTUgLTU1IDYxIC01NSA1IDAgMzAgLTIwIDU1IC00NCAyNSAtMjUKMTAwIC05MyAxNjYgLTE1MyAxODYgLTE2NyAzODYgLTM1MCA0MzAgLTM5MyAyMiAtMjIgNDUgLTQwIDUxIC00MCA1IDAgMzMgLTI1CjYxIC01NSAyOSAtMzAgNTUgLTU1IDU4IC01NSA0IDAgMzcgLTI3IDczIC02MCBsNjYgLTYwIDEyIDEzIGM2IDYgNzEgNzcgMTQ0CjE1NyA3MyA4MCAxNTIgMTY2IDE3NiAxOTEgMjQgMjUgNDQgNDkgNDQgNTQgMCA0IDI3IDM1IDYwIDY5IDMzIDM0IDEzNiAxNDQKMjI5IDI0NSBsMTcwIDE4NSAtMTIgMjAgYy02IDEyIC0xMCAyOSAtOCAzOSBsMiAxNyAtOSAwIC05IDAgLTE4IDYzIGMtOSAzNAotMjIgNzEgLTI4IDgyIC02IDExIC0xMiAyNSAtMTIgMzAgLTEgNiAtNiAyMiAtMTMgMzcgLTYgMTUgLTE5IDUzIC0yOCA4NSAtOQozMiAtMjMgNjcgLTMwIDc4IC02IDExIC0yMiA1NCAtMzMgOTYgLTEyIDQxIC0yOSA5MyAtNDAgMTE1IC0xMCAyMSAtMjIgNTcKLTI1IDc5IC00IDIyIC0xNiA1OCAtMjYgODAgLTEwIDIyIC0yOCA3MiAtNDAgMTEwIC0xMiAzOSAtMjQgNzcgLTI3IDg1IC00IDgKLTcgMTcgLTcgMjAgLTEgMyAtNSAxMSAtOSAxOCBsLTggMTIgMzg1IDM4MyBjMzg2IDM4MyA4NjkgODU4IDE0MzEgMTQwOCAxNjUKMTYyIDMwMyAyOTkgMzA2IDMwNCA0IDYgOSAxMzAgMTMgMjc2IGw2IDI2NiAtMTEzIDEwMyBjLTYxIDU2IC0xNDMgMTI5IC0xODEKMTYzIC0zNyAzNCAtMTAyIDk1IC0xNDMgMTM1IC00MSAzOSAtODAgNzEgLTg2IDcxIC03IC0xIC00MSAtNiAtNzcgLTExeiIvPgo8cGF0aCBkPSJNMjc0NCA0ODMwIGMtMjMxIC0yMzcgLTQ0MSAtNDU2IC00NjkgLTQ4NiAtMjcgLTMwIC0xMTIgLTExOCAtMTg5Ci0xOTUgbC0xMzkgLTE0MSAxOCAtMzcgYzEwIC0yMCAxOSAtMzggMjAgLTQxIDAgLTMgNiAtMTQgMTEgLTI1IDYgLTExIDE5IC00NAozMCAtNzIgMTAgLTI5IDIxIC01MyAyNSAtNTMgMyAwIDE5IC0zNCAzNCAtNzUgMTUgLTQxIDMxIC03NSAzNiAtNzUgNSAwIDkgLTYKOSAtMTQgMCAtNyAxMiAtNDAgMjcgLTcyIDE1IC0zMyAyNyAtNjEgMjggLTY0IDMgLTggNTMgLTExNyA4OCAtMTkwIGwzMCAtNjUKMjYwIC0yNjcgMjU5IC0yNjYgNDcgMTUgYzI1IDggNTQgMTkgNjQgMjQgMTAgNSA1NSAyMSAxMDAgMzUgNDUgMTMgOTMgMzEgMTA3CjM4IDE0IDggNTIgMjEgODUgMzEgMzMgOSA2MiAyMCA2NSAyNCA3IDkgMTIxIDQ0IDEyNyAzOCAyIC0zIC0xMiAtMjcgLTMxIC01NQotMjAgLTI3IC0zNiAtNTMgLTM2IC01OCAwIC01IC0yNyAtNDcgLTYxIC05NCAtMzMgLTQ3IC02NSAtOTUgLTcwIC0xMDcgLTUKLTEzIC0xMyAtMjMgLTE5IC0yMyAtNSAwIC0xMCAtNSAtMTAgLTExIDAgLTcgLTE2IC0zNCAtMzUgLTYwIC00MiAtNTggLTQzCi02NyAtMTAgLTc5IDE0IC01IDI1IC0xNCAyNSAtMjAgMCAtNSA2IC0xMCAxMyAtMTAgNiAwIDM1IC0xOCA2NCAtMzkgMjggLTIyCjYyIC00NSA3NSAtNTIgMTIgLTYgMzAgLTE4IDM4IC0yNSAxNCAtMTQgMTUzIC0xMDggMTg4IC0xMjkgOSAtNSAyMSAtMTYgMjUKLTIyIDQgLTcgMTMgLTEzIDIwIC0xMyA3IDAgMjggLTEzIDQ3IC0yOSA0OCAtMzkgODcgLTU3IDE0MCAtNjYgMjUgLTQgNDcgLTExCjUwIC0xNCAzIC00IDU5IC0yMCAxMjUgLTM2IDY2IC0xNSAxMjUgLTMxIDEzMCAtMzUgNiAtNCAyMSAtMTAgMzUgLTEyIDU4IC0xMgoxOTcgLTUxIDIyNSAtNjMgMTcgLTcgNDAgLTE2IDUyIC0xOSBsMjEgLTcgMjMgMzMgYzEzIDE4IDgzIDEwMSAxNTYgMTg0IDczCjg0IDEzMyAxNTUgMTMzIDE1OSAwIDMgMTQgMTggMzAgMzIgMTcgMTMgMzAgMzEgMzAgMzkgbDAgMTQgMjUgMTYgYzE0IDkgMjUKMjEgMjUgMjYgMCA1IDU0IDcxIDEyMCAxNDcgNjYgNzYgMTIwIDE0MSAxMjAgMTQ0IDAgNCAxOCAyNSA0MCA0NyAyMiAyMiA0MAo0MyA0MCA0NyAwIDMgNTQgNjcgMTIwIDE0MyA2NiA3NiAxMjAgMTQxIDEyMCAxNDMgMCA2IDQ0IDU2IDkwIDEwMyBsMzAgMzAgMAoxNyAwIDE3IC0xMCAwIGMtNiAwIC0zMCAxOCAtNTMgNDAgLTExNyAxMTEgLTE2MCAxNTAgLTE2NCAxNTAgLTIgMCAtMTEyIDk5Ci0yNDMgMjIwIC0xMzEgMTIxIC0yNDIgMjIwIC0yNDUgMjIwIC00IDAgLTI5IDIzIC01NyA1MiAtMjggMjkgLTU4IDU3IC02OCA2MwotMTAgNSAtMTIwIDEwMyAtMjQ0IDIxOCAtMTI0IDExNCAtMjI3IDIwNyAtMjMwIDIwNyAtMyAwIC0yOCAyNSAtNTcgNTUgLTI4CjMwIC01OCA1NSAtNjUgNTUgLTcgMCAtMjIgMTIgLTM0IDI4IC0xMSAxNSAtMzYgMzggLTU0IDUyIC0xOSAxNCAtMTMxIDExNAotMjQ5IDIyMyAtMTE5IDEwOCAtMjE4IDE5NyAtMjIwIDE5NyAtMiAwIC0yNyAyMSAtNTUgNDggLTI4IDI2IC03MCA2NCAtOTQgODQKLTQxIDM0IC0xMzEgMTE0IC0xODkgMTY2IGwtMjYgMjMgLTQxOSAtNDMxeiIvPgo8L2c+Cjwvc3ZnPgo=",
    "composerSolid": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMjggMTI4Ij48cmVjdCB3aWR0aD0iMTI4IiBoZWlnaHQ9IjEyOCIgcng9IjI4IiBmaWxsPSJjb2xvcihkaXNwbGF5LXAzIDAuMDc1IDAuMDYzIDAuMDYzIC8gMSkiLz48aW1hZ2Ugd2lkdGg9IjEyOCIgaGVpZ2h0PSIxMjgiIGhyZWY9ImRhdGE6aW1hZ2Uvc3ZnK3htbDtiYXNlNjQsUEhOMlp5QjNhV1IwYUQwaU9ESXdJaUJvWldsbmFIUTlJamd5TUNJZ2RtbGxkMEp2ZUQwaU5EWWdORFlnTkRJd0lEUXlNQ0lnWm1sc2JEMGlibTl1WlNJZ2VHMXNibk05SW1oMGRIQTZMeTkzZDNjdWR6TXViM0puTHpJd01EQXZjM1puSWo0S1BIQmhkR2dnWkQwaVRUTXlNQ0F5TWpSV016VXlTREU1TWxZeU1qUklNekl3V2lJZ1ptbHNiRDBpSXpWQk5UZzFPQ0l2UGdvOGNHRjBhQ0JtYVd4c0xYSjFiR1U5SW1WMlpXNXZaR1FpSUdOc2FYQXRjblZzWlQwaVpYWmxibTlrWkNJZ1pEMGlUVE00TkNBME1UWklNVEk0VmprMlNETTRORlkwTVRaYVRUTXlNQ0F4TmpCSU1Ua3lWak0xTWtnek1qQldNVFl3V2lJZ1ptbHNiRDBpZDJocGRHVWlMejRLUEM5emRtYytDZz09Ii8+PC9zdmc+",
    "composerGradient": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMjggMTI4Ij48ZGVmcz48bGluZWFyR3JhZGllbnQgaWQ9ImJnIiB4Mj0iMCIgeTI9IjEiPjxzdG9wIG9mZnNldD0iMCIgc3RvcC1jb2xvcj0iY29sb3IoZGlzcGxheS1wMyAwIDAuMDI2MTUgMC4xMDQ1OSAvIDEpIi8+PHN0b3Agb2Zmc2V0PSIxIiBzdG9wLWNvbG9yPSJjb2xvcihkaXNwbGF5LXAzIDAuMDA2IDAuMDA5IDAuMDIyIC8gMSkiLz48L2xpbmVhckdyYWRpZW50PjwvZGVmcz48cmVjdCB3aWR0aD0iMTI4IiBoZWlnaHQ9IjEyOCIgcng9IjI4IiBmaWxsPSJ1cmwoI2JnKSIvPjxpbWFnZSB3aWR0aD0iMTI4IiBoZWlnaHQ9IjEyOCIgaHJlZj0iZGF0YTppbWFnZS9zdmcreG1sO2Jhc2U2NCxQSE4yWnlCNGJXeHVjejBpYUhSMGNEb3ZMM2QzZHk1M015NXZjbWN2TWpBd01DOXpkbWNpSUhkcFpIUm9QU0l4TURJMElpQm9aV2xuYUhROUlqRXdNalFpSUhacFpYZENiM2c5SWpBZ01DQXhNREkwSURFd01qUWlQZ29nSUR4bklHWnBiR3c5SWlObU5HWTJabVlpUGdvZ0lDQWdQSEpsWTNRZ2VEMGlNVGt3SWlCNVBTSXlOekFpSUhkcFpIUm9QU0l6TnpRaUlHaGxhV2RvZEQwaU5EZzBJaUJ5ZUQwaU56WWlMejRLSUNBZ0lEeHlaV04wSUhnOUlqVTVNQ0lnZVQwaU1qY3dJaUIzYVdSMGFEMGlNalEwSWlCb1pXbG5hSFE5SWpJeU9TSWdjbmc5SWpZeUlpOCtDaUFnSUNBOGNtVmpkQ0I0UFNJMU9UQWlJSGs5SWpVeU5TSWdkMmxrZEdnOUlqSTBOQ0lnYUdWcFoyaDBQU0l5TWpraUlISjRQU0kyTWlJdlBnb2dJRHd2Wno0S1BDOXpkbWMrIi8+PC9zdmc+",
    "nestedMedia": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZlcnNpb249IjEuMSIgeG1sbnM6eGxpbms9Imh0dHA6Ly93d3cudzMub3JnLzE5OTkveGxpbmsiIHdpZHRoPSI1MTIiIGhlaWdodD0iNTEyIj48c3ZnIHdpZHRoPSI1MTIiIGhlaWdodD0iNTEyIiB2aWV3Qm94PSIwIDAgNTEyIDUxMiIgZmlsbD0ibm9uZSIgeG1sbnM9Imh0dHA6Ly93d3cudzMub3JnLzIwMDAvc3ZnIj4KPHJlY3Qgd2lkdGg9IjUxMiIgaGVpZ2h0PSI1MTIiIGZpbGw9IiMxMzEwMTAiPjwvcmVjdD4KPHBhdGggZD0iTTMyMCAyMjRWMzUySDE5MlYyMjRIMzIwWiIgZmlsbD0iIzVBNTg1OCI+PC9wYXRoPgo8cGF0aCBmaWxsLXJ1bGU9ImV2ZW5vZGQiIGNsaXAtcnVsZT0iZXZlbm9kZCIgZD0iTTM4NCA0MTZIMTI4Vjk2SDM4NFY0MTZaTTMyMCAxNjBIMTkyVjM1MkgzMjBWMTYwWiIgZmlsbD0id2hpdGUiPjwvcGF0aD4KPC9zdmc+PHN0eWxlPkBtZWRpYSAocHJlZmVycy1jb2xvci1zY2hlbWU6IGxpZ2h0KSB7IDpyb290IHsgZmlsdGVyOiBub25lOyB9IH0KQG1lZGlhIChwcmVmZXJzLWNvbG9yLXNjaGVtZTogZGFyaykgeyA6cm9vdCB7IGZpbHRlcjogbm9uZTsgfSB9Cjwvc3R5bGU+PC9zdmc+",
    "insetPlate": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMDI0IDEwMjQiPgogIDxyZWN0IHg9IjYwIiB5PSI2MCIgd2lkdGg9IjkwNCIgaGVpZ2h0PSI5MDQiIHJ4PSIyMDAiIGZpbGw9IiMwMDAwMDAiLz4KICA8Y2lyY2xlIGN4PSI1MTIiIGN5PSIzODIiIHI9IjE2MCIgZmlsbD0iI2ZmMmEyYSIvPgogIDxwYXRoIGQ9Ik00NTEgNDkwSDU3M0w2MzIgNzgwSDM5MloiIGZpbGw9IiNmZjJhMmEiLz4KPC9zdmc+Cg==",
    "pixelRune": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIxNiIgaGVpZ2h0PSIxNiIgdmlld0JveD0iMCAwIDE2IDE2IiBzaGFwZS1yZW5kZXJpbmc9ImNyaXNwRWRnZXMiIGZpbGw9IiM1NGIzZmQiPjxyZWN0IHg9IjMiIHk9IjEiIHdpZHRoPSI0IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIzIiB5PSIyIiB3aWR0aD0iNSIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMyIgeT0iMyIgd2lkdGg9IjYiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjMiIHk9IjQiIHdpZHRoPSIzIiBoZWlnaHQ9IjEiLz48cmVjdCB4PSI3IiB5PSI0IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMyIgeT0iNSIgd2lkdGg9IjMiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjgiIHk9IjUiIHdpZHRoPSIzIiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIzIiB5PSI2IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iOCIgeT0iNiIgd2lkdGg9IjMiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjMiIHk9IjciIHdpZHRoPSIzIiBoZWlnaHQ9IjEiLz48cmVjdCB4PSI3IiB5PSI3IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMyIgeT0iOCIgd2lkdGg9IjYiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjMiIHk9IjkiIHdpZHRoPSI1IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIzIiB5PSIxMCIgd2lkdGg9IjYiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjMiIHk9IjExIiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iNyIgeT0iMTEiIHdpZHRoPSIzIiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIzIiB5PSIxMiIgd2lkdGg9IjMiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjgiIHk9IjEyIiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMyIgeT0iMTMiIHdpZHRoPSIzIiBoZWlnaHQ9IjEiLz48cmVjdCB4PSI5IiB5PSIxMyIgd2lkdGg9IjMiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjMiIHk9IjE0IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMTAiIHk9IjE0IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PC9zdmc+Cg==",
    "pixelAbattoir": "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIxNiIgaGVpZ2h0PSIxNiIgdmlld0JveD0iMCAwIDE2IDE2IiBzaGFwZS1yZW5kZXJpbmc9ImNyaXNwRWRnZXMiPjxnIGZpbGw9IiNmZjJhMmEiIHRyYW5zZm9ybT0idHJhbnNsYXRlKDAgMCkgc2NhbGUoMSkiPjxyZWN0IHg9IjUiIHk9IjAiIHdpZHRoPSI2IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIzIiB5PSIxIiB3aWR0aD0iMTAiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjIiIHk9IjIiIHdpZHRoPSIxMiIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMSIgeT0iMyIgd2lkdGg9IjE0IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIxIiB5PSI0IiB3aWR0aD0iNCIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iNyIgeT0iNCIgd2lkdGg9IjIiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjExIiB5PSI0IiB3aWR0aD0iNCIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMCIgeT0iNSIgd2lkdGg9IjUiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjciIHk9IjUiIHdpZHRoPSIyIiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIxMSIgeT0iNSIgd2lkdGg9IjUiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjAiIHk9IjYiIHdpZHRoPSI1IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSI3IiB5PSI2IiB3aWR0aD0iMiIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMTEiIHk9IjYiIHdpZHRoPSI1IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIwIiB5PSI3IiB3aWR0aD0iNSIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iNyIgeT0iNyIgd2lkdGg9IjIiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjExIiB5PSI3IiB3aWR0aD0iNSIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMCIgeT0iOCIgd2lkdGg9IjE2IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSIwIiB5PSI5IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iNCIgeT0iOSIgd2lkdGg9IjgiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjEzIiB5PSI5IiB3aWR0aD0iMyIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMCIgeT0iMTAiIHdpZHRoPSI0IiBoZWlnaHQ9IjEiLz48cmVjdCB4PSI1IiB5PSIxMCIgd2lkdGg9IjYiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjEyIiB5PSIxMCIgd2lkdGg9IjQiIGhlaWdodD0iMSIvPjxyZWN0IHg9IjEiIHk9IjExIiB3aWR0aD0iNCIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMTEiIHk9IjExIiB3aWR0aD0iNCIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMSIgeT0iMTIiIHdpZHRoPSIxNCIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMiIgeT0iMTMiIHdpZHRoPSIxMiIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iMyIgeT0iMTQiIHdpZHRoPSIxMCIgaGVpZ2h0PSIxIi8+PHJlY3QgeD0iNSIgeT0iMTUiIHdpZHRoPSI2IiBoZWlnaHQ9IjEiLz48L2c+PC9zdmc+Cg==",
    "rasterTile": "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAALQAAAC0CAIAAACyr5FlAAACV0lEQVR4nOzdwWnDMABAUaXtAO0Uhuw/S6BTJAuYttBLL7+2T3LgvbMOQnwksEF6GRBeBgRxkMRBEgdJHCRxkMRBEgdJHCRxkMRBEgdJHKS3/UO/rtcx1WNdPz4//xlwX5b319cxz/ln+ONyu+0caecgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYMkDpI4SOIgiYN04Hrrx7qO0zv/JJ9iGX9dBgTHCkkcJHGQxEESB0kcJHGQxEESB+nA5/P7sozZNt9eHLM9+wz/OhDH9Dcv9/yVmP506OaY6cu4n2OFJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImD5JJakp2DJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDdODu86/rdUz1WNfNa+en331+8hn+uNxuO0faOUjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIImDJA6SOEjiIB243vqxruP0zj/Jp1jGX16kJjlWSOIgiYMkDpI4SOIgiYMkDpI4SAc+n9+XZcy2+fbimO3ZZ/jXgTimv3m556/E9KdDN8dMX8b9HCskcZDEQRIHSRwkcZDEQRIHSRwkcZDEQfoGAAD//3tJkLYAAAAGSURBVAMAkqVPHvN2s2MAAAAASUVORK5CYII=",
  ]

  private static func rgbaBytes(of cgImage: CGImage) throws -> (bytes: [UInt8], width: Int, height: Int, stride: Int) {
    let data = try #require(cgImage.dataProvider?.data)
    return ([UInt8](data as Data), cgImage.width, cgImage.height, cgImage.bytesPerRow)
  }

  private static func corpusIcon(_ key: String) throws -> ProjectIcon {
    let uri = try #require(Self.corpusDataURIs[key], "missing fixture \(key)")
    return try #require(ProjectIcon(dataURL: uri), "failed to decode \(key)")
  }

  @Test func rendersFullIconCorpusWithAccurateGeometry() throws {
    // 1. droplet: arcs + scale(1.5) transform -> red height ~62-70% (old hand-rolled parser collapsed to 19.8%).
    let droplet = try Self.corpusIcon("droplet")
    #expect(droplet.backing == .fullBleed)
    #expect(droplet.hasTransparentCorners)
    #expect(droplet.edgeBackdropRGBA != nil)
    let dCG = try #require(droplet.image.cgImage)
    let dInfo = try Self.rgbaBytes(of: dCG)
    var dMinY = dInfo.height, dMaxY = -1
    for y in 0..<dInfo.height {
      for x in 0..<dInfo.width {
        let o = y * dInfo.stride + x * 4
        if dInfo.bytes[o] > 140 && dInfo.bytes[o + 1] < 90 {
          dMinY = min(dMinY, y)
          dMaxY = max(dMaxY, y)
        }
      }
    }
    let dropletFrac = Double(dMaxY - dMinY + 1) / Double(dInfo.height)
    #expect(dropletFrac >= 0.62 && dropletFrac <= 0.72, "droplet height fraction was \(dropletFrac)")

    // 2. hexagon: scale(0.76) transform -> white stroke height ~68-78% (old parser dropped scale -> 95.3%).
    let hexagon = try Self.corpusIcon("hexagon")
    #expect(hexagon.backing == .fullBleed)
    #expect(hexagon.hasTransparentCorners)
    #expect(hexagon.edgeBackdropRGBA != nil)
    let hCG = try #require(hexagon.image.cgImage)
    let hInfo = try Self.rgbaBytes(of: hCG)
    var hMinY = hInfo.height, hMaxY = -1
    for y in 0..<hInfo.height {
      for x in 0..<hInfo.width {
        let o = y * hInfo.stride + x * 4
        if dBrightness(hInfo.bytes, o) > 180 {
          hMinY = min(hMinY, y)
          hMaxY = max(hMaxY, y)
        }
      }
    }
    let hexFrac = Double(hMaxY - hMinY + 1) / Double(hInfo.height)
    #expect(hexFrac >= 0.66 && hexFrac <= 0.78, "hexagon height fraction was \(hexFrac)")

    // 3. progressArc: 270-degree arc covers top-right, bottom-right, and bottom-left quadrants.
    let progressArc = try Self.corpusIcon("progressArc")
    #expect(progressArc.backing == .fullBleed)
    #expect(!progressArc.hasTransparentCorners)
    #expect(progressArc.edgeBackdropRGBA == nil)
    let pCG = try #require(progressArc.image.cgImage)
    let pInfo = try Self.rgbaBytes(of: pCG)
    var qTR = 0, qBR = 0, qBL = 0, qTL = 0
    for y in 0..<pInfo.height {
      for x in 0..<pInfo.width {
        let o = y * pInfo.stride + x * 4
        if pInfo.bytes[o + 1] > 140 && Int(pInfo.bytes[o + 1]) - Int(pInfo.bytes[o]) > 20 {
          if x >= pInfo.width / 2 && y < pInfo.height / 2 { qTR += 1 }
          if x >= pInfo.width / 2 && y >= pInfo.height / 2 { qBR += 1 }
          if x < pInfo.width / 2 && y >= pInfo.height / 2 { qBL += 1 }
          if x < pInfo.width / 2 && y < pInfo.height / 2 { qTL += 1 }
        }
      }
    }
    #expect(qTR > 100 && qBR > 100 && qBL > 100)
    #expect(qTL < qTR / 2)

    // 4. potraceMark: external DOCTYPE + scale(0.1,-0.1) Y-flip -> decodes .paddedLight (previously nil!).
    let potrace = try Self.corpusIcon("potraceMark")
    #expect(potrace.backing == .paddedLight)
    #expect(!potrace.isCrispEdges)

    // 5. composerSolid & composerGradient: Display P3 wrapper + embedded sub-SVG.
    for key in ["composerSolid", "composerGradient"] {
      let icon = try Self.corpusIcon(key)
      #expect(icon.backing == .fullBleed)
      #expect(icon.hasTransparentCorners)
      #expect(icon.edgeBackdropRGBA != nil)
      #expect(icon.image.cgImage?.colorSpace?.name == CGColorSpace.displayP3)
    }

    // 6. nestedMedia: identical light/dark filter:none -> single PNG without duplicate darkPNG.
    let nestedMedia = try Self.corpusIcon("nestedMedia")
    #expect(nestedMedia.backing == .fullBleed)
    #expect(!nestedMedia.hasTransparentCorners)
    #expect(nestedMedia.darkPNG == nil)

    // 7. insetPlate: true ~5.9% outer gutter cropped cleanly to edges.
    let insetPlate = try Self.corpusIcon("insetPlate")
    #expect(insetPlate.backing == .fullBleed)
    let iCG = try #require(insetPlate.image.cgImage)
    let iInfo = try Self.rgbaBytes(of: iCG)
    // Mid-edge pixel at top row (w/2, 1) must now be opaque after gutter crop.
    #expect(iInfo.bytes[1 * iInfo.stride + (iInfo.width / 2) * 4 + 3] > 240)

    // 8. pixelRune & pixelAbattoir: crispEdges at exact 1x 16x16 native grid, zero AA.
    for key in ["pixelRune", "pixelAbattoir"] {
      let crisp = try Self.corpusIcon(key)
      #expect(crisp.backing == .paddedDark)
      #expect(crisp.isCrispEdges)
      #expect(crisp.crispPixelSize == 16)
      let cCG = try #require(crisp.image.cgImage)
      let cInfo = try Self.rgbaBytes(of: cCG)
      #expect(cInfo.width == 16 && cInfo.height == 16)
      let allBinaryAlpha = stride(from: 0, to: cInfo.bytes.count, by: 4).allSatisfy {
        cInfo.bytes[$0 + 3] == 0 || cInfo.bytes[$0 + 3] == 255
      }
      #expect(allBinaryAlpha, "\(key) should have zero antialiased alpha pixels")
    }

    // 9. rasterTile (PNG) & built-in openCodeFaviconSVG.
    let raster = try Self.corpusIcon("rasterTile")
    #expect(raster.backing == .fullBleed)
    #expect(!raster.hasTransparentCorners)

    let builtIn = try #require(ProjectIcon(data: ProjectMark.openCodeFaviconSVG))
    #expect(builtIn.backing == .fullBleed)
    #expect(!builtIn.hasTransparentCorners)
  }

  private func dBrightness(_ bytes: [UInt8], _ offset: Int) -> Int {
    (Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])) / 3
  }

  @Test func preservesDisplayP3GamutAndMapsSRGBAccurately() throws {
    let svg = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 3 1">
      <rect x="0" y="0" width="1" height="1" fill="color(display-p3 1 0 0 / 1)"/>
      <rect x="1" y="0" width="1" height="1" fill="#ff0000"/>
      <rect x="2" y="0" width="1" height="1" fill="#808080"/>
    </svg>
    """.utf8)
    let icon = try #require(ProjectIcon(data: svg))
    let cg = try #require(icon.image.cgImage)
    #expect(cg.colorSpace?.name == CGColorSpace.displayP3)

    // Verify Display P3 survives encodePNG + cachedPNG reload without re-encoding.
    let reloaded = try #require(ProjectIcon(cachedPNG: icon.png, backing: icon.backing))
    #expect(reloaded.png == icon.png)
    #expect(reloaded == icon)
    let rCG = try #require(reloaded.image.cgImage)
    #expect(rCG.colorSpace?.name == CGColorSpace.displayP3)

    let info = try Self.rgbaBytes(of: cg)
    let cy = info.height / 2
    let p3Off = cy * info.stride + (info.width / 6) * 4
    let srgbOff = cy * info.stride + (info.width / 2) * 4
    let greyOff = cy * info.stride + (info.width * 5 / 6) * 4

    // Wide-gamut P3 red stays saturated (255, 0, 0).
    #expect(info.bytes[p3Off] > 250 && info.bytes[p3Off + 1] < 5 && info.bytes[p3Off + 2] < 5)
    // sRGB red maps accurately into Display P3 ~(234, 51, 35).
    #expect((231...237).contains(info.bytes[srgbOff]))
    #expect((48...54).contains(info.bytes[srgbOff + 1]))
    #expect((32...38).contains(info.bytes[srgbOff + 2]))
    // Neutral grey maps bit-exact (r == g == b == 128).
    #expect(info.bytes[greyOff] == 128 && info.bytes[greyOff + 1] == 128 && info.bytes[greyOff + 2] == 128)
  }

  @Test func prefersColorSchemeProducesDynamicLightAndDarkImageAsset() async throws {
    let adaptiveSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
      <style>
        .bg { fill: #f0f0f0; }
        .fg { fill: #101010; }
        @media (prefers-color-scheme: dark) {
          .bg { fill: #101010; }
          .fg { fill: #f0f0f0; }
        }
      </style>
      <rect class="bg" width="64" height="64"/>
      <rect class="fg" x="16" y="16" width="32" height="32"/>
    </svg>
    """
    let dataURI = "data:image/svg+xml;base64," + Data(adaptiveSVG.utf8).base64EncodedString()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("adaptive-icon-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }

    let server = OpenCodeServer(url: "https://example.com:4096", username: "u", password: "p")
    let request = ProjectIconRequest(server: server, projectID: "prj_adaptive", source: dataURI)
    let loader = ProjectIconLoader(fetch: { _, _, _ in throw URLError(.notConnectedToInternet) }, directory: directory)
    let loaded = try #require((await loader.load(request)).icon)
    #expect(loaded.isThemeAdaptive)
    #expect(loaded.darkPNG != nil)

    let lightCG = try #require(loaded.image.imageAsset?.image(with: UITraitCollection(userInterfaceStyle: .light)).cgImage)
    let darkCG = try #require(loaded.image.imageAsset?.image(with: UITraitCollection(userInterfaceStyle: .dark)).cgImage)
    let lightInfo = try Self.rgbaBytes(of: lightCG)
    let darkInfo = try Self.rgbaBytes(of: darkCG)
    // Corner pixel (2, 2): light bg is #f0f0f0, dark bg is #101010.
    #expect(lightInfo.bytes[2 * lightInfo.stride + 2 * 4] > 220)
    #expect(darkInfo.bytes[2 * darkInfo.stride + 2 * 4] < 30)

    // Cold disk-cache reload preserves exact PNG bytes with zero re-encoding.
    let coldLoader = ProjectIconLoader(fetch: { _, _, _ in throw URLError(.notConnectedToInternet) }, directory: directory)
    let fromDisk = try #require((await coldLoader.load(request)).icon)
    #expect(fromDisk.isThemeAdaptive)
    #expect(fromDisk.png == loaded.png)
    #expect(fromDisk.darkPNG == loaded.darkPNG)
    #expect(fromDisk == loaded)
  }

  @Test func prepareCropsOnlyTrueOuterGutter() throws {
    // Full-bleed pre-rounded rx = 0.25*W (tf ~0.049 > 0.04, insetX == 0, insetY == 0): MUST NOT crop or zoom!
    let fullBleedRounded = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120">
      <rect width="120" height="120" rx="30" fill="#18181b"/>
      <rect x="30" y="30" width="60" height="60" fill="#ffffff"/>
    </svg>
    """.utf8)
    let fbIcon = try #require(ProjectIcon(data: fullBleedRounded))
    #expect(fbIcon.backing == .fullBleed)
    #expect(fbIcon.hasTransparentCorners)
    let fbInfo = try Self.rgbaBytes(of: try #require(fbIcon.image.cgImage))
    var wMinX = fbInfo.width, wMaxX = -1
    for x in 0..<fbInfo.width {
      let o = (fbInfo.height / 2) * fbInfo.stride + x * 4
      if fbInfo.bytes[o] > 200 { wMinX = min(wMinX, x); wMaxX = max(wMaxX, x) }
    }
    // Inner white square is 60/120 = 50% (exactly 60 px wide, not zoomed to ~64 px).
    let whiteWidth = wMaxX - wMinX + 1
    #expect((58...62).contains(whiteWidth), "full-bleed rounded icon should not zoom; white width=\(whiteWidth)")

    // True 6% inset plate (7 px gutter on 120 px canvas): cropped by gutter = inset + 1 without extra +3% zoom.
    let insetSVG = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120">
      <rect x="7" y="7" width="106" height="106" rx="20" fill="#18181b"/>
      <rect x="35" y="35" width="50" height="50" fill="#ffffff"/>
    </svg>
    """.utf8)
    let insetIcon = try #require(ProjectIcon(data: insetSVG))
    #expect(insetIcon.backing == .fullBleed)
    let inInfo = try Self.rgbaBytes(of: try #require(insetIcon.image.cgImage))
    // Top mid-edge is opaque after stripping the 7 px gutter.
    #expect(inInfo.bytes[1 * inInfo.stride + (inInfo.width / 2) * 4 + 3] > 240)
    var iMinX = inInfo.width, iMaxX = -1
    for x in 0..<inInfo.width {
      let o = (inInfo.height / 2) * inInfo.stride + x * 4
      if inInfo.bytes[o] > 200 { iMinX = min(iMinX, x); iMaxX = max(iMaxX, x) }
    }
    // Expected width after cropping 8 px/side (104 -> 120): 50 * 120 / 104 ~= 57.7 px.
    let croppedWhite = iMaxX - iMinX + 1
    #expect((55...60).contains(croppedWhite), "expected ~58 px without extra +3% zoom; got \(croppedWhite)")
  }

  @Test func hostileSVGsRejectedSafelyFrom512KBStackThread() throws {
    let billionLaughs = Data("""
    <?xml version="1.0"?>
    <!DOCTYPE svg [
      <!ENTITY a "lol">
      <!ENTITY b "&a;&a;&a;&a;&a;&a;">
    ]>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect width="16" height="16" fill="#fff"/></svg>
    """.utf8)

    let internalSubset = Data("""
    <!DOCTYPE svg [ <!ELEMENT svg ANY> ]>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect width="16" height="16" fill="#fff"/></svg>
    """.utf8)

    let validExternalDoctype = Data("""
    <?xml version="1.0" standalone="no"?>
    <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 20010904//EN"
     "http://www.w3.org/TR/2001/REC-SVG-20010904/DTD/svg10.dtd">
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
      <rect width="8" height="16" fill="#000"/>
    </svg>
    """.utf8)

    let deepNested = Data((
      ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">"##
        + String(repeating: "<g>", count: 200)
        + ##"<rect width="16" height="16" fill="#fff"/>"##
        + String(repeating: "</g>", count: 200)
        + "</svg>"
    ).utf8)

    var useBomb = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><defs><rect id="g0" width="1" height="1" fill="#fff"/>"##
    for lvl in 1...25 {
      useBomb += "<g id=\"g\(lvl)\"><use href=\"#g\(lvl - 1)\"/><use href=\"#g\(lvl - 1)\"/><use href=\"#g\(lvl - 1)\"/></g>"
    }
    useBomb += ##"</defs><use href="#g25"/></svg>"##

    let cssBomb = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
      <style>g g g g g g g g g g g rect { fill: red; }</style>
      <g><rect width="16" height="16"/></g>
    </svg>
    """.utf8)

    let externalImg = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
      <image width="16" height="16" href="https://example.com/x.png"/>
    </svg>
    """.utf8)

    final class Results: @unchecked Sendable {
      var passed = false
      var failureReason: String?
      let payloads: (Data, Data, Data, Data, Data, Data, Data)
      init(_ payloads: (Data, Data, Data, Data, Data, Data, Data)) { self.payloads = payloads }
    }
    let box = Results((billionLaughs, internalSubset, validExternalDoctype, deepNested, Data(useBomb.utf8), cssBomb, externalImg))
    let rawBox = Unmanaged.passRetained(box).toOpaque()

    var attr = pthread_attr_t()
    pthread_attr_init(&attr)
    pthread_attr_setstacksize(&attr, 512 * 1024)
    var thread: pthread_t?
    let entry: @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? = { ptr in
      let res = Unmanaged<Results>.fromOpaque(ptr).takeUnretainedValue()
      let (bl, dtd, valid, deep, bomb, css, ext) = res.payloads
      if RuneSVGEngine.rasterize(data: bl, maxSide: 64) != nil {
        res.failureReason = "billion laughs was not rejected"
      } else if RuneSVGEngine.rasterize(data: dtd, maxSide: 64) != nil {
        res.failureReason = "internal DTD subset was not rejected"
      } else if RuneSVGEngine.rasterize(data: valid, maxSide: 64) == nil {
        res.failureReason = "valid external DOCTYPE was rejected"
      } else if RuneSVGEngine.rasterize(data: deep, maxSide: 64) != nil {
        res.failureReason = "200-deep nested <g> was not rejected"
      } else if RuneSVGEngine.rasterize(data: bomb, maxSide: 64) != nil {
        res.failureReason = "<use> DAG bomb was not rejected"
      } else if RuneSVGEngine.rasterize(data: css, maxSide: 64) != nil {
        res.failureReason = "CSS backtracking bomb was not rejected"
      } else if RuneSVGEngine.rasterize(data: ext, maxSide: 64) != nil {
        res.failureReason = "external image SVG did not return nil"
      } else {
        res.passed = true
      }
      return nil
    }
    let rc = pthread_create(&thread, &attr, entry, rawBox)
    pthread_attr_destroy(&attr)
    #expect(rc == 0)
    if let thread {
      pthread_join(thread, nil)
    }
    Unmanaged<Results>.fromOpaque(rawBox).release()
    #expect(box.passed, "\(box.failureReason ?? "unknown failure")")
  }

  @Test func memoryWarningReleasesDecodedIcons() async throws {
    let center = NotificationCenter()
    let loader = ProjectIconLoader(fetch: { _, _, _ in throw URLError(.badURL) },
                                   directory: nil, notificationCenter: center)
    let server = OpenCodeServer(url: "https://example.com", username: "", password: "")
    let request = ProjectIconRequest(server: server, projectID: "icon", source: ProjectMark.openCodeFaviconURL)
    weak var image: UIImage?
    do {
      let result = await loader.load(request)
      image = try #require(result.icon).image
    }
    #expect(image != nil)
    center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    #expect(loader.cached(request) == nil)
    #expect(image == nil)
  }

  @Test func asyncRasterizationMatchesSynchronousOutput() async throws {
    let data = ProjectMark.openCodeFaviconSVG
    let asyncResult = try #require(await RuneSVGEngine.rasterizeAsync(data: data, maxSide: 120))
    let syncResult = try #require(RuneSVGEngine.rasterize(data: data, maxSide: 120))
    #expect(asyncResult.cgImage.width == syncResult.cgImage.width)
    #expect(asyncResult.cgImage.dataProvider?.data == syncResult.cgImage.dataProvider?.data)
  }

  @Test func externalHTTPAndTailnetOverridesRemainSupported() {
    let server = OpenCodeServer(url: "https://remote.example.com:4096", username: "u", password: "p")
    for source in ["http://100.64.0.1/icon.svg", "http://example.com/icon.svg", "https://0x.org/icon.svg"] {
      let built = ProjectIconLoader.buildURLRequest(for: source, server: server)
      #expect(built != nil)
      #expect(built?.isServerRoute == false)
      #expect(built?.request.value(forHTTPHeaderField: "Authorization") == nil)
    }
  }
}
