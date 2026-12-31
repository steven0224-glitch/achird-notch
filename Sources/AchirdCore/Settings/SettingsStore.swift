import Foundation
import Observation

@MainActor @Observable
public final class SettingsStore {
    public var settings: AppSettings {
        didSet { save() }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "AppSettings.v1") {
        self.defaults = defaults
        self.key = key
        self.settings = AppSettings.decodeMerged(defaults.data(forKey: key))
    }

    public func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
