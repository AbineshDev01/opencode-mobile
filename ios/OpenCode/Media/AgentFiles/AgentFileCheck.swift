import ComposableArchitecture
import Foundation

/// Whether a file a session named is there, so Session Media lists only
/// files that exist instead of tiles that open "File Not Found".
nonisolated enum AgentFileCheck: Equatable, Sendable {
  /// There, at `reference`: a bare name found in a subfolder resolves to its path.
  case found(AgentFileReference)
  case missing
}

nonisolated struct AgentFileCheckClient: Sendable {
  /// One read of the file's first two bytes in the session folder. A bare
  /// name that isn't at the root is looked up by its exact name and
  /// resolves only when one file has it (none or several: missing). Any
  /// other failure, the find's included, counts as found, so a slow or offline server never hides a card.
  var check: @Sendable (_ server: OpenCodeServer, _ directory: String, _ reference: AgentFileReference) async -> AgentFileCheck

  /// Checks a file in the session's own folder only: reading one outside
  /// starts a server location for its folder.
  static func checks(_ reference: AgentFileReference, directory: String?) -> Bool {
    guard reference.kind.showsCard, let target = reference.target(in: directory) else { return false }
    return AgentImagePlan.isInside(target, directory: directory)
  }

  /// A relative path or bare name the folder's root doesn't have: the one file
  /// matching it, or missing for none or several. Only a 404 hides a file,
  /// so a find that fails keeps it.
  static func found(afterRootMiss reference: AgentFileReference, server: OpenCodeServer, directory: String) async -> AgentFileCheck {
    @Dependency(\.openCodeClient) var client
    let query = AgentFileLookup.normalizedRelative(reference.path)
    guard let files = try? await client.findFiles(server, directory, query, findLimit) else { return .found(reference) }
    guard let target = AgentFileLookup.uniqueFindMatch(for: reference, in: files, directory: directory) else { return .missing }
    return .found(AgentFileReference(path: target.relativePath, line: reference.line))
  }

  /// A machine file is there when its folder's listing names it. Only a 404
  /// (no such folder or machine) hides it; an offline machine (503) keeps it.
  static func found(onMachine file: MachinePath, reference: AgentFileReference, server: OpenCodeServer) async -> AgentFileCheck {
    @Dependency(\.openCodeClient) var client
    guard let folder = file.parent else { return .missing }
    do throws(OpenCodeClientError) {
      let entries = try await client.listMachineFiles(server, folder.query)
      // The listing may spell the folder differently (`~` expanded); the name is enough.
      let caseless = MachinePath.isDrive(file.path)
      let listed = entries.contains { entry in
        guard !entry.isDirectory, let name = entry.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { return false }
        return caseless ? name.lowercased() == file.name.lowercased() : name == file.name
      }
      return listed ? .found(reference) : .missing
    } catch {
      return error.statusCode == 404 ? .missing : .found(reference)
    }
  }

  static let concurrentChecks = 4
  static let findLimit = 50
}

nonisolated extension AgentFileCheckClient: DependencyKey {
  static let liveValue = Self { server, directory, reference in
    if let file = reference.target(in: directory)?.machine {
      return await found(onMachine: file, reference: reference, server: server)
    }
    guard let target = reference.target(in: directory), let request = server.fileReadRequest(target) else {
      return .found(reference)
    }
    do {
      _ = try await AgentFileLoader.probe(request, server: server)
      return .found(reference)
    } catch AgentFileError.notFound {
      guard reference.isRelativeForFallback else { return .missing }
    } catch {
      return .found(reference)
    }
    return await found(afterRootMiss: reference, server: server, directory: directory)
  }

  /// Inert: every file is there.
  static let testValue = Self { _, _, reference in .found(reference) }
}

nonisolated extension DependencyValues {
  var agentFileCheck: AgentFileCheckClient {
    get { self[AgentFileCheckClient.self] }
    set { self[AgentFileCheckClient.self] = newValue }
  }
}
