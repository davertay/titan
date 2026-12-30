#if DEBUG
  import Foundation

  public enum PreviewLaunch {
    /// Also set by `scripts/screenshot.sh`.
    public static let environmentKey = "TITAN_SCREEN"

    /// Returns the screen requested in the environment, or nil for a normal launch.
    /// Exits the process if the requested screen does not exist, so that scripts fail fast.
    public static func requestedScreen(in screens: [PreviewScreen]) -> PreviewScreen? {
      do {
        return try resolve(environment: ProcessInfo.processInfo.environment, screens: screens)
      } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(EX_USAGE)
      }
    }

    static func resolve(environment: [String: String], screens: [PreviewScreen]) throws(UnknownScreen) -> PreviewScreen? {
      guard let id = environment[environmentKey], !id.isEmpty else { return nil }
      guard let screen = screens.first(where: { $0.id == id }) else {
        throw UnknownScreen(id: id, available: screens.map(\.id))
      }
      return screen
    }
  }

  struct UnknownScreen: Error, Equatable, CustomStringConvertible {
    let id: String
    let available: [String]

    var description: String {
      "Unknown screen '\(id)'. Available screens: \(available.sorted().joined(separator: ", "))"
    }
  }
#endif
