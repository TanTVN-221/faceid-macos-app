import Foundation
import Security

/// Selection is per bundle ID. The saved path disambiguates copies for menu launches.
struct AppTarget: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL?

    static func allowed(_ id: String) -> Bool {
        let excluded: Set<String> = [
            "local.javis.braveguard", "com.apple.finder", "com.apple.dock",
            "com.apple.loginwindow", "com.apple.systempreferences", "com.apple.systemsettings",
            "com.apple.systemuiserver", "com.apple.controlcenter", "com.apple.securityagent",
            "com.apple.activitymonitor", "com.apple.keychainaccess", "com.apple.authorizationhost",
            "com.apple.windowmanager", "com.apple.notificationcenterui", "com.apple.systemevents"
        ]
        return !id.isEmpty && id != Bundle.main.bundleIdentifier && !excluded.contains(id.lowercased())
    }

    static func inspect(_ input: URL) -> Self? {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              !url.deletingLastPathComponent().path.lowercased().contains(".app/"),
              url.deletingLastPathComponent().pathExtension.lowercased() != "app",
              !url.path.hasPrefix("/System/Library/"), let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, allowed(id),
              let info = bundle.infoDictionary, info["CFBundlePackageType"] as? String == "APPL",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
        else { return nil }
        for key in ["LSBackgroundOnly", "LSUIElement"] {
            if let value = info[key], (String(describing: value) as NSString).boolValue { return nil }
        }
        let title = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return AppTarget(id: id, name: title, url: url)
    }

    static func discover() -> [Self] {
        let manager = FileManager.default
        let roots = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                     manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var byID = [String: Self]()
        for root in roots {
            let files = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])) ?? []
            for file in files.sorted(by: { $0.path < $1.path }) where file.pathExtension.lowercased() == "app" {
                if let app = inspect(file), byID[app.id] == nil { byID[app.id] = app }
            }
        }
        return Array(byID.values)
    }

    // Capture a signed app's designated requirement, which can survive vendor updates.
    var signingRequirement: Data? {
        guard let url else { return nil }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var data: CFData?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyData(requirement, [], &data) == errSecSuccess else { return nil }
        return data as Data?
    }

    func matches(_ stored: Data?) -> Bool {
        guard let stored else { return true }
        guard let url else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithData(stored as CFData, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess
    }
}
