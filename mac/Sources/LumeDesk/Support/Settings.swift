import Foundation

public final class Settings {
    public static let shared = Settings()

    private let defaults: UserDefaults

    public static let defaultIgnoredNotificationBundles: [String] = [
        "com.apple.controlcenter.notifications.focus"
    ]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var serialPort: String? {
        get {
            let value = defaults.string(forKey: "serialPort")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (value?.isEmpty == false) ? value : nil
        }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: "serialPort")
            } else {
                defaults.removeObject(forKey: "serialPort")
            }
        }
    }

    public var bleIdentifier: UUID? {
        get {
            guard let raw = defaults.string(forKey: "bleIdentifier") else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            if let newValue {
                defaults.set(newValue.uuidString, forKey: "bleIdentifier")
            } else {
                defaults.removeObject(forKey: "bleIdentifier")
            }
        }
    }

    public var ignoredNotificationBundles: Set<String> {
        get {
            if let stored = defaults.stringArray(forKey: "ignoredNotificationBundles") {
                return Set(stored)
            }
            return Set(Self.defaultIgnoredNotificationBundles)
        }
        set {
            defaults.set(Array(newValue).sorted(), forKey: "ignoredNotificationBundles")
        }
    }

    public var hasInitializedLaunchAtLogin: Bool {
        get { defaults.bool(forKey: "hasInitializedLaunchAtLogin") }
        set { defaults.set(newValue, forKey: "hasInitializedLaunchAtLogin") }
    }
}
