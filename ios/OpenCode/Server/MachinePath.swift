import Foundation

/// A file on one of the computers or workspaces paired with the server, as the
/// agent names it: `<machine>:<path>` (`lnx:/home/kit/out.mp4`,
/// `win:C:\Users\kit\a.png`, `mac:~/a.png`, `wrk_01JQ7:/workspace/a.txt`).
/// Mirrors opencode's `parseMachinePath` and its shared cases
/// (`OpenCodeTests/machine-paths.json`): a lower-case name of two or more
/// characters (so a drive `C:` is never a machine) or a `wrk_…` workspace,
/// not `local`, then an absolute path that isn't URL-like (`//…`, `\\…`).
nonisolated struct MachinePath: Hashable, Sendable {
  var machine: String
  /// `/…`, `~` or `~/…`, and on a machine also `~\…` or a drive (`C:\…` or `C:/…`).
  var path: String

  init?(_ raw: String) {
    guard let colon = raw.firstIndex(of: ":") else { return nil }
    let machine = String(raw[..<colon])
    let path = String(raw[raw.index(after: colon)...])
    guard machine != "local", path.range(of: #"^[\\/]{2}"#, options: .regularExpression) == nil,
          Self.isWorkspace(machine)
            ? Self.isAbsolute(path, workspace: true)
            : machine.wholeMatch(of: /[a-z][a-z0-9-]{1,62}/) != nil && Self.isAbsolute(path)
    else { return nil }
    self.init(machine: machine, path: path)
  }

  init(machine: String, path: String) {
    self.machine = machine
    self.path = path
  }

  static func isWorkspace(_ machine: String) -> Bool {
    machine.wholeMatch(of: /wrk_[A-Za-z0-9_-]+/) != nil
  }

  /// As the server roots them: a workspace takes `/`, `~` and `~/`; a machine
  /// also a drive and `~\`, on Windows.
  static func isAbsolute(_ path: String, workspace: Bool = false) -> Bool {
    path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") || (!workspace && (path.hasPrefix("~\\") || isDrive(path)))
  }

  static func isDrive(_ path: String) -> Bool {
    path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil
  }

  /// As the machine file routes take it: a drive or `~\` path with forward slashes.
  var query: String {
    let slashed = Self.isDrive(path) || path.hasPrefix("~\\")
    return machine + ":" + (slashed ? path.replacingOccurrences(of: "\\", with: "/") : path)
  }

  /// `relative` on the same machine, resolved against this folder: an
  /// absolute path keeps its own root.
  func resolving(_ relative: String) -> MachinePath {
    if Self.isAbsolute(relative, workspace: Self.isWorkspace(machine)) { return MachinePath(machine: machine, path: relative) }
    let separator = Self.isDrive(path) ? "\\" : "/"
    let base = path.hasSuffix("/") || path.hasSuffix("\\") ? String(path.dropLast()) : path
    return MachinePath(machine: machine, path: base + separator + relative)
  }

  /// The folder holding it (`lnx:/home/kit` for `lnx:/home/kit/a.mp4`); nil at a root.
  var parent: MachinePath? {
    guard let slash = path.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return nil }
    var folder = String(path[..<slash])
    // `/` and `C:/` keep their separator.
    if folder.isEmpty || (Self.isDrive(path) && folder.count == 2) { folder.append(path[slash]) }
    return folder == path ? nil : MachinePath(machine: machine, path: folder)
  }

  /// The last component.
  var name: String {
    path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
  }
}
