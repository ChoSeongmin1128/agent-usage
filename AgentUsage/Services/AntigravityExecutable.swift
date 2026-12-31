import CryptoKit
import Darwin
import Foundation
import Security

/// 서명을 확인한 AGY 실행 파일
nonisolated struct AntigravityExecutable: Equatable, Sendable {
    let url: URL
    let identity: AntigravityFileIdentity
}

/// 확인한 바로 그 파일인지 견주는 값. 경로만으로는 확인한 뒤에 다른 파일로 바뀐 것을 알 수 없다.
nonisolated struct AntigravityFileIdentity: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let size: UInt64
    let changedSeconds: Int64
    let changedNanoseconds: Int64
    let sha256: String

    fileprivate init(_ status: stat, sha256: String) {
        device = UInt64(bitPattern: Int64(status.st_dev))
        inode = UInt64(status.st_ino)
        size = UInt64(status.st_size)
        changedSeconds = Int64(status.st_ctimespec.tv_sec)
        changedNanoseconds = Int64(status.st_ctimespec.tv_nsec)
        self.sha256 = sha256
    }

    init(device: UInt64, inode: UInt64, size: UInt64, changedSeconds: Int64, changedNanoseconds: Int64, sha256: String) {
        (self.device, self.inode, self.size) = (device, inode, size)
        (self.changedSeconds, self.changedNanoseconds, self.sha256) = (changedSeconds, changedNanoseconds, sha256)
    }
}

nonisolated protocol AntigravityFileInspecting: Sendable {
    func identity(at url: URL) -> AntigravityFileIdentity?
    /// 파일을 다시 읽지 않고 그대로인지 본다.
    func isUnchanged(_ identity: AntigravityFileIdentity, at url: URL) -> Bool
}

nonisolated struct AntigravityFileInspector: AntigravityFileInspecting {
    func identity(at url: URL) -> AntigravityFileIdentity? {
        withOpenFile(at: url) { descriptor, before in
            var hasher = SHA256()
            var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
            while true {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    hasher.update(data: buffer[..<count])
                } else if count == 0 {
                    break
                } else if errno != EINTR {
                    return nil
                }
            }
            // 읽는 동안 바뀌지 않았는지
            var after = stat()
            guard fstat(descriptor, &after) == 0, before.st_mode == after.st_mode, before.st_nlink == after.st_nlink
            else { return nil }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let identity = AntigravityFileIdentity(before, sha256: digest)
            return identity == AntigravityFileIdentity(after, sha256: digest) ? identity : nil
        }
    }

    /// 고치거나, 다른 파일로 바꾸거나, 권한과 주인을 바꾸면 이 값들이 달라진다. 150MB가 넘어 매번 다시 읽지 않는다.
    func isUnchanged(_ identity: AntigravityFileIdentity, at url: URL) -> Bool {
        withOpenFile(at: url) { _, status in AntigravityFileIdentity(status, sha256: identity.sha256) == identity } ?? false
    }

    private func withOpenFile<Result>(at url: URL, _ body: (Int32, stat) -> Result?) -> Result? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.isTrustedExecutable, status.st_size >= 0 else { return nil }
        return body(descriptor, status)
    }
}

nonisolated extension stat {
    /// 나나 root만 고칠 수 있는, 이름이 하나뿐인 실행 파일
    var isTrustedExecutable: Bool {
        st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && st_mode & 0o111 != 0 && st_mode & 0o022 == 0
            && (st_uid == geteuid() || st_uid == 0) && st_nlink == 1
    }
}

/// 실행하지 않고 서명만 읽는다.
nonisolated protocol AntigravitySignatureInspecting: Sendable {
    /// 서명이 온전하고 `requirement`에 맞으면 서명한 이름과 팀
    func signature(at url: URL, meeting requirement: String) -> AntigravitySignature?
}

nonisolated struct AntigravitySignature: Equatable, Sendable {
    /// Google이 AGY를 배포할 때 쓰는 서명
    static let official = Self(identifier: "cli", team: "EQHXZ8M8AV")
    static let requirement = """
        identifier "\(official.identifier)" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\(official.team)"
        """

    let identifier: String
    let team: String
}

nonisolated struct AntigravitySignatureInspector: AntigravitySignatureInspecting {
    func signature(at url: URL, meeting requirement: String) -> AntigravitySignature? {
        var code: SecStaticCode?
        var parsed: SecRequirement?
        let flags = SecCSFlags(
            rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSRestrictSymlinks))
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(requirement as CFString, SecCSFlags(), &parsed) == errSecSuccess, let parsed,
            SecStaticCodeCheckValidity(code, flags, parsed) == errSecSuccess,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &information)
                == errSecSuccess,
            let values = information as? [String: Any],
            let identifier = values[kSecCodeInfoIdentifier as String] as? String,
            let team = values[kSecCodeInfoTeamIdentifier as String] as? String
        else { return nil }
        return AntigravitySignature(identifier: identifier, team: team)
    }
}

nonisolated protocol AntigravityExecutableChecking: Sendable {
    func isTrusted(_ executable: AntigravityExecutable) -> Bool
}

/// 실행하기 직전에 다시 본다. 찾은 뒤에 바뀐 파일은 실행하지 않는다.
nonisolated final class AntigravityExecutableCheck: AntigravityExecutableChecking, @unchecked Sendable {
    private let files: any AntigravityFileInspecting
    private let signatures: any AntigravitySignatureInspecting
    private let lock = NSLock()
    private var trusted: Set<AntigravityFileIdentity> = []

    init(
        files: any AntigravityFileInspecting = AntigravityFileInspector(),
        signatures: any AntigravitySignatureInspecting = AntigravitySignatureInspector()
    ) {
        (self.files, self.signatures) = (files, signatures)
    }

    func isTrusted(_ executable: AntigravityExecutable) -> Bool {
        let (url, identity) = (executable.url, executable.identity)
        // 서명과 해시는 파일을 다 읽어야 해 한 번만 본다.
        if lock.withLock({ trusted.contains(identity) }) { return files.isUnchanged(identity, at: url) }
        guard signatures.signature(at: url, meeting: AntigravitySignature.requirement) == .official,
            files.identity(at: url) == identity
        else { return false }
        _ = lock.withLock { trusted.insert(identity) }
        return true
    }
}
