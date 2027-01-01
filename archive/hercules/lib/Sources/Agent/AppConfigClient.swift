import Dependencies
import DependenciesMacros
import Foundation

/// Reads and writes the global ``AppConfig``. The live value touches `~/.hercules/config.json`; the
/// test and preview values keep the config in memory so tests and previews never touch the real file.
@DependencyClient
public struct AppConfigClient: Sendable {
    /// Loads the persisted config, falling back to defaults. Tolerant — never throws.
    public var load: @Sendable () -> AppConfig = { AppConfig() }
    /// Persists the config to disk.
    public var save: @Sendable (_ config: AppConfig) throws -> Void
    /// Loads the persisted config, applies `mutate` and saves it, so a caller changing some fields
    /// keeps whatever another caller saved to the rest since it last loaded.
    public var update: @Sendable (_ mutate: (inout AppConfig) -> Void) throws -> Void
}

extension AppConfigClient: DependencyKey {
    public static let liveValue = AppConfigClient(
        load: { AppConfig.load() },
        save: { try $0.save() },
        update: { mutate in
            var config = AppConfig.load()
            mutate(&config)
            try config.save()
        }
    )

    public static var testValue: AppConfigClient { inMemory() }

    public static var previewValue: AppConfigClient { inMemory() }

    /// A client over a config held in memory, starting as `config`. Each save and update lands in
    /// `saved`, which stays `nil` until the first one, so a test can check what was written, if anything.
    public static func inMemory(
        _ config: AppConfig = AppConfig(),
        saved: LockIsolated<AppConfig?> = LockIsolated(nil)
    ) -> AppConfigClient {
        AppConfigClient(
            load: { saved.value ?? config },
            save: { saved.setValue($0) },
            update: { mutate in
                var updated = saved.value ?? config
                mutate(&updated)
                saved.withValue { [updated] in $0 = updated }
            }
        )
    }
}

extension DependencyValues {
    public var appConfigClient: AppConfigClient {
        get { self[AppConfigClient.self] }
        set { self[AppConfigClient.self] = newValue }
    }
}
