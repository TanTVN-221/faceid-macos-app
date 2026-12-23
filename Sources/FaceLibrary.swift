import Foundation
import Security
import LocalAuthentication

struct SavedFace: Identifiable, Equatable {
    let id: String
    let name: String
}

struct RegisteredFace {
    let face: SavedFace
    let profile: FaceProfile
}

struct FaceLibrary {
    let service: String
    init(service: String = "local.javis.BraveGuard.face2d.v1") { self.service = service }

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrSynchronizable as String: false]
    }

    @MainActor
    func list(allowInteraction: Bool = false) throws -> [SavedFace] {
        if allowInteraction { return try list(context: nil) }
        return try silently { try list(context: $0) }
    }

    @MainActor
    func unlockProfiles() throws -> (profiles: [RegisteredFace], unreadable: [SavedFace], needsPIN: [SavedFace]) {
        try silently { context in
            var profiles = [RegisteredFace]()
            var unreadable = [SavedFace]()
            var needsPIN = [SavedFace]()
            for face in try list(context: context) {
                do {
                    let profile = try read(face.id, context: context)
                    guard profile.pin?.isCurrent == true else { needsPIN.append(face); continue }
                    profiles.append(RegisteredFace(face: face, profile: profile))
                } catch {
                    unreadable.append(face)
                }
            }
            return (profiles, unreadable, needsPIN)
        }
    }

    /// The existing ad-hoc builds use the macOS file-based Keychain. Its ACL dialogs
    /// use the legacy interaction switch; modern items use the per-query LA context.
    @MainActor
    private func silently<T>(_ action: (LAContext) throws -> T) throws -> T {
        var previous = DarwinBoolean(true)
        try check(SecKeychainGetUserInteractionAllowed(&previous))
        try check(SecKeychainSetUserInteractionAllowed(false))
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        let context = LAContext()
        context.interactionNotAllowed = true
        return try action(context)
    }

    private func list(context: LAContext?) throws -> [SavedFace] {
        var query = base
        if let context { query[kSecUseAuthenticationContext as String] = context }
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let items = result as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        return items.compactMap { item -> SavedFace? in
            guard let id = item[kSecAttrAccount as String] as? String else { return nil }
            let name = item[kSecAttrLabel as String] as? String ?? uiText("Khuôn mặt đã lưu", "Saved face")
            return SavedFace(id: id, name: id == "local-reference" ? uiText("Mẫu khuôn mặt ban đầu", "Original face profile") : name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func read(_ id: String, context: LAContext? = nil) throws -> FaceProfile {
        var query = base
        if let context { query[kSecUseAuthenticationContext as String] = context }
        query[kSecAttrAccount as String] = id
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        try check(SecItemCopyMatching(query as CFDictionary, &item))
        guard let data = item as? Data, data.count < 150_000,
              let profile = try? JSONDecoder().decode(FaceProfile.self, from: data), profile.isValid
        else { throw CocoaError(.fileReadCorruptFile) }
        return profile
    }

    func save(_ profile: FaceProfile, name: String, pin: FacePIN) throws -> SavedFace {
        guard pin.isCurrent else { throw CocoaError(.validationMissingMandatoryProperty) }
        var profile = profile
        profile.setAccess([])
        profile.pin = pin
        let face = SavedFace(id: UUID().uuidString, name: name)
        var query = base
        query[kSecAttrAccount as String] = face.id
        query[kSecAttrLabel as String] = name
        query[kSecValueData as String] = try JSONEncoder().encode(profile)
        try check(SecItemAdd(query as CFDictionary, nil))
        return face
    }

    func update(_ id: String, profile: FaceProfile) throws -> FaceProfile {
        var replacement = profile
        let previous = try read(id)
        replacement.pin = previous.pin
        replacement.setAccess(previous.allowedApps)
        try write(id, profile: replacement)
        return replacement
    }

    func setAccess(_ apps: Set<String>?, for id: String) throws {
        var profile = try read(id)
        profile.setAccess(apps)
        try write(id, profile: profile)
    }

    func setPIN(_ pin: FacePIN, for id: String) throws {
        var profile = try read(id)
        profile.pin = pin
        try write(id, profile: profile)
    }

    private func write(_ id: String, profile: FaceProfile) throws {
        guard profile.pin?.isCurrent == true else { throw CocoaError(.validationMissingMandatoryProperty) }
        var query = base
        query[kSecAttrAccount as String] = id
        let data = try JSONEncoder().encode(profile)
        guard data.count < 150_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let changes = [kSecValueData as String: data]
        try check(SecItemUpdate(query as CFDictionary, changes as CFDictionary))
    }

    func delete(_ id: String) throws {
        var query = base
        query[kSecAttrAccount as String] = id
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
