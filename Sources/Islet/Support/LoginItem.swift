import Foundation
import ServiceManagement

/// Opens Islet at login. Islet's ad-hoc signature is different in every build, so macOS can drop the
/// login item when the app is updated; Islet remembers the choice and registers the new build.
enum LoginItem {
    private static let wantedKey = "openAtLogin", buildKey = "openAtLoginBuild"
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        UserDefaults.standard.set(on, forKey: wantedKey)
        UserDefaults.standard.set(currentBuild, forKey: buildKey)
    }

    enum Step: Equatable { case nothing, register, forget }

    /// - Same build but no longer on: it was removed in System Settings, so leave it off.
    /// - New build and no longer on: the update dropped it, so put it back.
    static func step(wanted: Bool, isOn: Bool, sameBuild: Bool) -> Step {
        guard wanted, !isOn else { return .nothing }
        return sameBuild ? .forget : .register
    }

    static func keepAfterUpdate() {
        let d = UserDefaults.standard
        let wanted = d.bool(forKey: wantedKey) || isOn
        guard wanted else { return }
        switch step(wanted: wanted, isOn: isOn, sameBuild: d.string(forKey: buildKey) == currentBuild) {
        case .register:
            do { try SMAppService.mainApp.register() } catch { NSLog("Islet: couldn't restore the login item: \(error)") }
        case .forget: d.set(false, forKey: wantedKey); return
        case .nothing: break
        }
        d.set(true, forKey: wantedKey)
        d.set(currentBuild, forKey: buildKey)
    }

    /// Changes whenever the app is replaced.
    private static var currentBuild: String {
        let path = Bundle.main.executablePath ?? ""
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return "\(Int(date?.timeIntervalSince1970 ?? 0))"
    }

    /// `Islet --login-item on|off|status`
    static func command(_ word: String) -> Int32 {
        do {
            if word == "on" { try set(true) } else if word == "off" { try set(false) }
        } catch { print("failed: \(error.localizedDescription)"); return 1 }
        let names: [SMAppService.Status: String] = [.enabled: "on", .notRegistered: "off", .requiresApproval: "needs approval in System Settings", .notFound: "off (not found)"]
        print("open at login:", names[SMAppService.mainApp.status] ?? "unknown")
        return 0
    }
}
