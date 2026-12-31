import Foundation

protocol ClaudeBrowserCookieImporting {
    nonisolated func discoverCandidates() -> [ClaudeBrowserSessionCandidate]
    nonisolated func attemptImport() throws -> ClaudeBrowserImportOutcome
}

final class ClaudeChromiumCookieImportService: ClaudeBrowserCookieImporting, @unchecked Sendable {
    typealias CandidateProvider = @Sendable () -> [ClaudeBrowserSessionCandidate]
    typealias DecryptionKeyProvider = @Sendable () throws -> [Data]
    typealias CookieReader =
        @Sendable (
            _ cookiesURL: URL,
            _ profileName: String,
            _ decryptionKeys: [Data]
        ) throws -> [ClaudeChromiumCookieRecord]

    private struct ProfileDescriptor: Sendable, Equatable {
        let profileName: String
        let displayName: String?
        let accountEmail: String?
    }

    private let family: ClaudeBrowserFamily
    private let candidateProvider: CandidateProvider?
    private let decryptionKeyProvider: DecryptionKeyProvider
    private let cookieReader: CookieReader

    nonisolated init(
        family: ClaudeBrowserFamily = .chrome,
        candidateProvider: CandidateProvider? = nil,
        decryptionKeyProvider: DecryptionKeyProvider? = nil,
        cookieReader: @escaping CookieReader = { cookiesURL, profileName, decryptionKeys in
            try ClaudeChromiumCookieReader.readCookies(
                cookiesURL: cookiesURL,
                profileName: profileName,
                decryptionKeys: decryptionKeys
            )
        }
    ) {
        self.family = family
        self.candidateProvider = candidateProvider
        self.decryptionKeyProvider =
            decryptionKeyProvider ?? {
                try ClaudeChromeSafeStorageKeyProvider(labels: family.safeStorageLabels, sourceName: family.displayName)
                    .loadDerivedKeysForUserInitiatedImport()
            }
        self.cookieReader = cookieReader
    }

    nonisolated func discoverCandidates() -> [ClaudeBrowserSessionCandidate] {
        if let candidateProvider {
            return candidateProvider()
        }
        let fileManager = FileManager.default
        let support = fileManager.realHomeDirectory.appendingPathComponent(
            "Library/Application Support", isDirectory: true)
        let browserRoot: URL
        switch family.storage {
        case .chromiumProfiles(let root):
            browserRoot = support.appendingPathComponent(root, isDirectory: true)
        case .chromiumSingle(let root):
            let appRoot = support.appendingPathComponent(root, isDirectory: true)
            guard let cookiesPath = self.resolveCookieDatabasePath(for: appRoot) else { return [] }
            return [
                ClaudeBrowserSessionCandidate(
                    family: family, profileName: "Default", cookiesPath: cookiesPath)
            ]
        case .firefox, .safari:
            return []
        }
        guard fileManager.fileExists(atPath: browserRoot.path) else {
            return []
        }

        let localState = browserRoot.appendingPathComponent("Local State", isDirectory: false)
        let localStatePath = fileManager.fileExists(atPath: localState.path) ? localState : nil

        return self.discoverProfiles(in: browserRoot, localStateURL: localStatePath).compactMap { profile in
            let profileDirectory = browserRoot.appendingPathComponent(profile.profileName, isDirectory: true)
            guard let cookiesPath = self.resolveCookieDatabasePath(for: profileDirectory) else { return nil }
            return ClaudeBrowserSessionCandidate(
                family: family,
                profileName: profile.profileName,
                profileDisplayName: profile.displayName,
                accountEmail: profile.accountEmail,
                cookiesPath: cookiesPath)
        }
    }

    nonisolated func attemptImport() throws -> ClaudeBrowserImportOutcome {
        let candidates = self.discoverCandidates()
        guard !candidates.isEmpty else {
            return .unavailable(
                message: self.manualGuidanceMessage(
                    discoveredProfiles: [],
                    failureDetails: [String(localized: "\(family.displayName) 프로필을 찾지 못했습니다.")]))
        }
        let decryptionKeys = try decryptionKeyProvider()

        var failureDetails: [String] = []
        if decryptionKeys.isEmpty {
            failureDetails.append(String(localized: "Keychain에서 \(family.displayName) Safe Storage 항목을 찾지 못했습니다."))
        }
        var importedSessions: [ClaudeBrowserImportedSession] = []
        var seenFingerprints = Set<String>()
        for candidate in candidates {
            do {
                let records = try cookieReader(
                    candidate.cookiesPath,
                    candidate.profileName,
                    decryptionKeys
                )

                if let sessionKey = ClaudeBrowserImportCollector.sessionKey(in: records) {
                    let fingerprint = ClaudeSessionKey.fingerprint(sessionKey)
                    if seenFingerprints.insert(fingerprint).inserted {
                        importedSessions.append(
                            ClaudeBrowserImportedSession(
                                family: family,
                                profileName: candidate.profileName,
                                profileDisplayName: candidate.profileDisplayName,
                                accountEmail: candidate.accountEmail,
                                sessionKey: sessionKey
                            )
                        )
                    }
                    continue
                }

                failureDetails.append(String(localized: "\(candidate.sourceDetail): Claude 로그인 정보를 찾지 못했습니다."))
            } catch {
                failureDetails.append("\(candidate.sourceDetail): \(error.localizedDescription)")
            }
        }

        if importedSessions.count == 1, let first = importedSessions.first {
            return .importedSession(first)
        }

        if importedSessions.count > 1 {
            return .importedSessionCandidates(importedSessions)
        }

        return .unavailable(
            message: self.manualGuidanceMessage(
                discoveredProfiles: candidates.map(\.sourceDetail),
                failureDetails: failureDetails))
    }

    private nonisolated func discoverProfiles(in browserRoot: URL, localStateURL: URL?) -> [ProfileDescriptor] {
        let fileManager = FileManager.default
        let localStateProfiles = self.profileDescriptors(fromLocalState: localStateURL)
        let contents =
            (try? fileManager.contentsOfDirectory(
                at: browserRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []

        let scannedProfiles = contents.compactMap { url -> (descriptor: ProfileDescriptor, rank: Int)? in
            let name = url.lastPathComponent
            guard self.isProfileDirectory(name, at: url) else { return nil }
            let descriptor = ProfileDescriptor(
                profileName: name,
                displayName: nil,
                accountEmail: nil
            )
            if name == "Default" {
                return (descriptor, 0)
            }

            let prefix = "Profile "
            guard name.hasPrefix(prefix),
                let number = Int(name.dropFirst(prefix.count)),
                number >= 1
            else {
                return nil
            }

            return (descriptor, number)
        }

        let orderedScannedProfiles =
            scannedProfiles
            .sorted { lhs, rhs in
                if lhs.rank == rhs.rank {
                    return lhs.descriptor.profileName.localizedStandardCompare(rhs.descriptor.profileName)
                        == .orderedAscending
                }
                return lhs.rank < rhs.rank
            }
            .map(\.descriptor)

        var orderedProfiles: [ProfileDescriptor] = []
        for profile in localStateProfiles + orderedScannedProfiles
        where !orderedProfiles.contains(where: { $0.profileName == profile.profileName }) {
            let profileDirectory = browserRoot.appendingPathComponent(profile.profileName, isDirectory: true)
            guard self.resolveCookieDatabasePath(for: profileDirectory) != nil else { continue }
            orderedProfiles.append(profile)
        }
        return orderedProfiles
    }

    private nonisolated func profileDescriptors(fromLocalState localStateURL: URL?) -> [ProfileDescriptor] {
        guard let localStateURL,
            let data = try? Data(contentsOf: localStateURL),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let profile = json["profile"] as? [String: Any],
            let infoCache = profile["info_cache"] as? [String: Any]
        else {
            return []
        }

        return infoCache.keys.sorted { lhs, rhs in
            if lhs == "Default" { return true }
            if rhs == "Default" { return false }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }.map { profileName in
            let info = infoCache[profileName] as? [String: Any]
            return ProfileDescriptor(
                profileName: profileName,
                displayName: self.firstNonEmptyString(in: info, keys: ["name", "shortcut_name", "gaia_name"]),
                accountEmail: self.firstNonEmptyString(in: info, keys: ["user_name", "email", "gaia_email"])
            )
        }
    }

    private nonisolated func firstNonEmptyString(in dictionary: [String: Any]?, keys: [String]) -> String? {
        guard let dictionary else { return nil }
        for key in keys {
            guard let value = dictionary[key] as? String else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private nonisolated func isProfileDirectory(_ name: String, at url: URL) -> Bool {
        guard name == "Default" || name.hasPrefix("Profile ") else { return false }

        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            return false
        }

        return self.resolveCookieDatabasePath(for: url) != nil
    }

    private nonisolated func resolveCookieDatabasePath(for profileDirectory: URL) -> URL? {
        let fileManager = FileManager.default
        let networkPath = profileDirectory.appendingPathComponent("Network/Cookies", isDirectory: false)
        if fileManager.fileExists(atPath: networkPath.path) {
            return networkPath
        }

        let legacyPath = profileDirectory.appendingPathComponent("Cookies", isDirectory: false)
        if fileManager.fileExists(atPath: legacyPath.path) {
            return legacyPath
        }

        return nil
    }

    private nonisolated func manualGuidanceMessage(discoveredProfiles: [String], failureDetails: [String]) -> String {
        let name = family.displayName
        let profileLine =
            discoveredProfiles.isEmpty
            ? String(localized: "\(name) 프로필을 찾지 못했습니다.")
            : String(localized: "확인한 프로필: \(discoveredProfiles.joined(separator: ", "))")

        var sections: [String] = [
            String(localized: "\(name)에서 Claude 로그인을 찾지 못했습니다."),
            profileLine,
            String(localized: "확인 순서:"),
            String(localized: "1. \(name)에서 claude.ai에 로그인했는지 확인"),
            String(localized: "2. 실제 사용 중인 프로필이 위 목록에 포함되는지 확인"),
            String(localized: "3. 계속 안 되면 세션 키를 직접 입력"),
        ]

        if !failureDetails.isEmpty {
            Logger.debug(String(localized: "\(name) 가져오기 실패 요약: \(failureDetails.prefix(3).joined(separator: " / "))"))
            sections.append(String(localized: "가져오기에 실패한 프로필: \(failureDetails.count)개"))
        }

        return sections.joined(separator: "\n")
    }
}
