import CryptoKit
import Darwin
import Foundation

/// CODEX_HOME 폴더 하나의 로그인
nonisolated enum CodexHomeAccount {
    static func authFile(in home: URL) -> URL { home.appendingPathComponent("auth.json") }

    /// `~/.codex-이름`처럼 둔 CODEX_HOME 폴더와 앱이 만든 폴더. auth.json이 있는 것만 본다.
    static func discoverHomes(home: URL = FileManager.default.realHomeDirectory, managedRoot: URL) -> [URL] {
        let siblings = ((try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(".codex-") || $0.lastPathComponent.hasPrefix(".codex_") }
        let managed =
            (try? FileManager.default.contentsOfDirectory(at: managedRoot, includingPropertiesForKeys: nil)) ?? []
        return (siblings.sorted { $0.path < $1.path } + managed.sorted { $0.path < $1.path }).filter {
            FileManager.default.fileExists(atPath: authFile(in: $0).path)
        }
    }

    /// 표시용으로만 id_token의 이메일을 읽는다. 서명 확인은 하지 않는다.
    /// 같은 이메일이 여러 워크스페이스에 있으므로 워크스페이스(account_id)까지 합쳐 계정을 가린다.
    static func owner(home: URL) -> CoreOwner? {
        guard let data = try? Data(contentsOf: authFile(in: home)) else { return nil }
        return CodexAuthFile(data)?.owner
    }

    /// Pins both filesystem objects and the exact credential bytes without retaining the credential.
    static func managedLoginRevision(home: URL, root: URL) -> ManagedLoginRevision? {
        guard isDirectChild(home, of: root), let rootFD = openDirectory(root) else { return nil }
        defer { close(rootFD) }
        return managedLoginRevision(name: home.lastPathComponent, parentFD: rootFD, rootFD: rootFD)
    }

    static func trashManagedLogin(
        home: URL, root: URL, expected: ManagedLoginRevision,
        beforeCapture: () throws -> Void = {},
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> ManagedLoginMoveResult {
        let name = home.lastPathComponent
        guard isDirectChild(home, of: root), let rootFD = openDirectory(root) else { return .changed }
        defer { close(rootFD) }
        guard managedLoginRevision(name: name, parentFD: rootFD, rootFD: rootFD) == expected else { return .changed }

        let stagingName = stagingPrefix + UUID().uuidString
        guard mkdirat(rootFD, stagingName, 0o700) == 0 else { return .failed }
        let stagingFD = openat(rootFD, stagingName, directoryFlags)
        guard stagingFD >= 0 else { return .failed }
        defer {
            // Leave an unreturned login intact, including its staging directory.
            if matchesEntry(stagingName, at: rootFD, descriptor: stagingFD) {
                _ = unlinkat(rootFD, stagingName, AT_REMOVEDIR)
            }
            close(stagingFD)
        }
        let originalName = Data(name.utf8)
        guard
            originalName.withUnsafeBytes({
                fsetxattr(stagingFD, restoreNameAttribute, $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }) == 0
        else { return .failed }
        let staged = root.appendingPathComponent(stagingName, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)

        do { try beforeCapture() } catch { return .failed }
        guard renameatx_np(rootFD, name, stagingFD, name, UInt32(RENAME_EXCL)) == 0 else {
            return errno == ENOENT ? .changed : .failed
        }

        func restore(or failure: ManagedLoginMoveResult) -> ManagedLoginMoveResult {
            guard renameatx_np(stagingFD, name, rootFD, name, UInt32(RENAME_EXCL)) == 0 else {
                let parent = currentDirectoryPath(stagingFD) ?? staged.deletingLastPathComponent()
                return .retained(parent.appendingPathComponent(name, isDirectory: true))
            }
            return failure
        }

        // Atomically capture the current path entry first. A replacement must
        // go back to its original slot without overwriting a newer login.
        let parent = staged.deletingLastPathComponent()
        guard let currentStagingFD = openDirectory(parent) else { return restore(or: .changed) }
        defer { close(currentStagingFD) }
        guard let stagingID = fileFingerprint(stagingFD),
            fileFingerprint(currentStagingFD) == stagingID,
            managedLoginRevision(name: name, parentFD: currentStagingFD, rootFD: rootFD) == expected
        else { return restore(or: .changed) }

        do {
            try trash(staged)
            return .moved
        } catch {
            return restore(or: .failed)
        }
    }

    /// Recover a move interrupted before Trash committed. Recovery never sends data to Trash.
    static func recoverManagedLoginMoves(root: URL) -> [URL] {
        guard let rootFD = openDirectory(root) else { return [] }
        defer { close(rootFD) }
        let candidates = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return candidates.sorted().compactMap { candidate in
            guard candidate.hasPrefix(stagingPrefix),
                UUID(uuidString: String(candidate.dropFirst(stagingPrefix.count))) != nil
            else { return nil }
            let stagingFD = openat(rootFD, candidate, directoryFlags)
            guard stagingFD >= 0 else { return nil }
            defer { close(stagingFD) }
            guard let name = originalLoginName(stagingFD) else { return nil }
            var staged = stat()
            if fstatat(stagingFD, name, &staged, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT, matchesEntry(candidate, at: rootFD, descriptor: stagingFD) {
                    _ = unlinkat(rootFD, candidate, AT_REMOVEDIR)
                }
                return nil
            }
            if staged.st_mode & S_IFMT == S_IFDIR,
                renameatx_np(stagingFD, name, rootFD, name, UInt32(RENAME_EXCL)) == 0
            {
                if matchesEntry(candidate, at: rootFD, descriptor: stagingFD) {
                    _ = unlinkat(rootFD, candidate, AT_REMOVEDIR)
                }
                return nil
            }
            // Reveal the containing directory for an unrecognized entry so Finder does not follow it.
            let parent = currentDirectoryPath(stagingFD) ?? root.appendingPathComponent(candidate, isDirectory: true)
            return staged.st_mode & S_IFMT == S_IFDIR
                ? parent.appendingPathComponent(name, isDirectory: true) : parent
        }
    }

    private static var stagingPrefix: String { ".pending-trash-" }
    private static var restoreNameAttribute: String { "com.agentusage.managed-login-original-name" }

    private static func originalLoginName(_ fd: Int32) -> String? {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_uid == geteuid(),
            metadata.st_mode & 0o777 == 0o700
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(NAME_MAX))
        let capacity = bytes.count
        let count = fgetxattr(fd, restoreNameAttribute, &bytes, capacity, 0, 0)
        guard count > 0, let name = String(bytes: bytes.prefix(count), encoding: .utf8),
            name != ".", name != "..", !name.hasPrefix(stagingPrefix),
            !name.contains("/"), !name.utf8.contains(0)
        else { return nil }
        return name
    }

    private static var directoryFlags: Int32 { O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC }

    private static func isDirectChild(_ child: URL, of parent: URL) -> Bool {
        child.deletingLastPathComponent().path == parent.path
            && !child.lastPathComponent.isEmpty && child.lastPathComponent != "." && child.lastPathComponent != ".."
            && !child.lastPathComponent.hasPrefix(stagingPrefix) && !child.lastPathComponent.utf8.contains(0)
    }

    private static func openDirectory(_ url: URL) -> Int32? {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else { return nil }
        var fd = open("/", directoryFlags)
        guard fd >= 0 else { return nil }
        for component in url.path.split(separator: "/") {
            guard component != ".", component != ".." else { close(fd); return nil }
            let next = openat(fd, String(component), directoryFlags)
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        return fd
    }

    private static func currentDirectoryPath(_ fd: Int32) -> URL? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0 else { return nil }
        return path.withUnsafeBufferPointer { buffer in
            guard let address = buffer.baseAddress else { return nil }
            return URL(fileURLWithFileSystemRepresentation: address, isDirectory: true, relativeTo: nil)
        }
    }

    private static func managedLoginRevision(name: String, parentFD: Int32, rootFD: Int32) -> ManagedLoginRevision? {
        let homeFD = openat(parentFD, name, directoryFlags)
        guard homeFD >= 0 else { return nil }
        defer { close(homeFD) }
        let authFD = openat(homeFD, "auth.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard authFD >= 0 else { return nil }
        let auth = FileHandle(fileDescriptor: authFD, closeOnDealloc: true)
        defer { try? auth.close() }
        guard let root = fileFingerprint(rootFD), let home = fileFingerprint(homeFD),
            let credential = fileFingerprint(authFD, regular: true),
            let data = try? auth.readToEnd(), let owner = CodexAuthFile(data)?.owner,
            credential == fileFingerprint(authFD, regular: true),
            matchesEntry(name, at: parentFD, descriptor: homeFD),
            matchesEntry("auth.json", at: homeFD, descriptor: authFD)
        else { return nil }
        return ManagedLoginRevision(
            owner: owner, revision: "\(root):\(home):\(credential):\(SHA256.hash(data: data))")
    }

    private static func fileFingerprint(_ fd: Int32, regular: Bool = false) -> String? {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0,
            metadata.st_mode & S_IFMT == (regular ? S_IFREG : S_IFDIR)
        else { return nil }
        let created = metadata.st_birthtimespec
        let object = "\(metadata.st_dev):\(metadata.st_ino):\(created.tv_sec):\(created.tv_nsec)"
        guard regular else { return object }
        let updated = metadata.st_mtimespec
        return "\(object):\(updated.tv_sec):\(updated.tv_nsec):\(metadata.st_size)"
    }

    private static func matchesEntry(_ name: String, at parentFD: Int32, descriptor: Int32) -> Bool {
        var entry = stat()
        var opened = stat()
        return fstatat(parentFD, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 && fstat(descriptor, &opened) == 0
            && entry.st_dev == opened.st_dev && entry.st_ino == opened.st_ino
    }
}
