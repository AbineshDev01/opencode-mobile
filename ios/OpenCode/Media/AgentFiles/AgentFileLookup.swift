import Foundation

/// Bounded, deterministic fallback resolution for relative file references
/// when a direct read from the session root returns 404 (`#67892`, `#248`).
nonisolated enum AgentFileLookup {
  static func normalizedRelative(_ path: String) -> String {
    var result = path.replacingOccurrences(of: "\\", with: "/")
    while result.hasPrefix("./") {
      result.removeFirst(2)
    }
    return result
  }

  /// Extracts candidate file paths and shell working directories (prefixed
  /// with `"dir:"`) from the session's loaded transcript items, newest first.
  static func transcriptCandidates(
    from items: [OpenCodeTranscriptItem],
    directory: String?
  ) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    let home = AgentFileReference.home(from: directory)

    func record(_ raw: String, isDirectory: Bool = false) {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, !trimmed.contains("*") else { return }
      let clean = isDirectory ? trimmed : (AgentFileReference.withLocation(trimmed)?.path ?? trimmed)
      let ref = AgentFileReference(path: clean)
      guard !clean.hasPrefix("~") || ref.isTildePath,
            let normalized = ref.target(in: directory, home: home)?.absolutePath else { return }
      let entry = isDirectory ? "dir:" + normalized : normalized
      let dedupKey = AgentFileReference.isWindowsAbsolute(normalized) ? entry.lowercased() : entry
      if seen.insert(dedupKey).inserted {
        result.append(entry)
      }
    }

    for item in items.reversed() {
      switch item {
      case let .tool(_, call):
        if let object = call.input.object {
          if call.name.lowercased() == "shell" || call.name.lowercased() == "bash" {
            for key in ["workdir", "cwd", "directory"] {
              if let dir = object[key]?.string { record(dir, isDirectory: true) }
            }
          } else {
            for key in ["filePath", "path", "file_path"] {
              if let file = object[key]?.string { record(file) }
            }
          }
        }
      case let .userFiles(_, files):
        for file in files {
          if let path = file.path { record(path) }
        }
      default:
        break
      }
    }
    return result
  }

  /// Up to `maxCount` candidate targets matching `reference` from transcript
  /// tool paths and shell working directories, ordered in-session first so
  /// extra server locations are never booted when an in-session match exists.
  static func matchingToolTargets(
    for reference: AgentFileReference,
    in directory: String?,
    home: String? = nil,
    candidates: [String],
    excluding triedAbsolutePath: String?,
    maxCount: Int = 2
  ) -> [AgentFileReference.Target] {
    guard reference.isRelativeForFallback, maxCount > 0 else { return [] }
    let rel = normalizedRelative(reference.path)
    guard !rel.isEmpty else { return [] }
    let isWindows = directory.map(AgentFileReference.isWindowsAbsolute) == true
    let suffix = "/" + (isWindows ? rel.lowercased() : rel)
    let excluded = isWindows ? triedAbsolutePath?.lowercased() : triedAbsolutePath

    var inSession: [AgentFileReference.Target] = []
    var outsideSession: [AgentFileReference.Target] = []
    var seenPaths: Set<String> = excluded.map { [$0] } ?? []

    for entry in candidates {
      let candidatePath: String
      if entry.hasPrefix("dir:") {
        let dir = String(entry.dropFirst(4))
        candidatePath = dir.hasSuffix("/") ? dir + rel : dir + "/" + rel
      } else {
        let comparable = isWindows ? entry.lowercased() : entry
        guard comparable.hasSuffix(suffix) else { continue }
        candidatePath = entry
      }
      let candidateRef = AgentFileReference(path: candidatePath, line: reference.line)
      guard let target = candidateRef.target(in: directory, home: home) else { continue }
      let key = isWindows ? target.absolutePath.lowercased() : target.absolutePath
      guard seenPaths.insert(key).inserted else { continue }
      if AgentImagePlan.isInside(target, directory: directory) {
        inSession.append(target)
      } else {
        outsideSession.append(target)
      }
    }
    return Array((inSession + outsideSession).prefix(maxCount))
  }

  /// Resolves a `GET /api/fs/find` response only when exactly one file
  /// unambiguously matches `reference`'s relative path.
  static func uniqueFindMatch(
    for reference: AgentFileReference,
    in files: [OpenCodeAutocompleteFile],
    directory: String
  ) -> AgentFileReference.Target? {
    guard reference.isRelativeForFallback else { return nil }
    let rel = normalizedRelative(reference.path)
    guard !rel.isEmpty else { return nil }
    let isWindows = AgentFileReference.isWindowsAbsolute(directory)
    let needle = isWindows ? rel.lowercased() : rel
    let suffix = "/" + needle

    let matches = files.filter { file in
      let candidate = normalizedRelative(file.relativePath)
      let comparable = isWindows ? candidate.lowercased() : candidate
      return comparable == needle || comparable.hasSuffix(suffix)
    }
    guard matches.count == 1, let match = matches.first else { return nil }
    return AgentFileReference(path: match.relativePath, line: reference.line).target(in: directory)
  }
}