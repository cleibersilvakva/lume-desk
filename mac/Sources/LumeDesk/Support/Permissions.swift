import AppKit
import Foundation

public enum PermissionStatus: Equatable {
    case ok
    case denied
    case unknown
    case error(String)

    public var label: String {
        switch self {
        case .ok: return "ok"
        case .denied: return "falta"
        case .unknown: return "verificando…"
        case .error(let msg): return msg
        }
    }
}

public final class Permissions {
    public var bluetooth: PermissionStatus = .unknown
    public var automationSpotify: PermissionStatus = .unknown
    public var fullDiskAccess: PermissionStatus = .unknown
    public var accessibility: PermissionStatus = .unknown

    public init() {}

    public var hasMissingPermissions: Bool {
        if case .denied = bluetooth { return true }
        if case .denied = automationSpotify { return true }
        if case .denied = fullDiskAccess { return true }
        return false
    }

    public static func openBluetoothSettings() {
        openPrivacyPane("Privacy_Bluetooth")
    }

    public static func openAutomationSettings() {
        openPrivacyPane("Privacy_Automation")
    }

    public static func openFullDiskAccessSettings() {
        openPrivacyPane("Privacy_AllFiles")
    }

    public static func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    private static func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
