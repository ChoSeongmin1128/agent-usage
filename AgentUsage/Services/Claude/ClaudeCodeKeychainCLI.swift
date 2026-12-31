import Foundation

/// Claude Code는 Keychain 항목을 `/usr/bin/security`로 쓰고 읽어서, 항목의 접근 목록이 `security`를 믿는다.
/// 같은 도구로 읽고 쓰면 Claude Code처럼 확인 창이 뜨지 않고, 앱이 직접 접근하면 로그인 Keychain 암호를 묻는다.
nonisolated enum ClaudeCodeKeychainCLI {
    enum Outcome: Equatable, Sendable {
        case payload(String)
        case notFound
        case failed
    }

    static let executable = URL(fileURLWithPath: "/usr/bin/security")
    static let itemNotFoundStatus: Int32 = 44
    static let timeout: TimeInterval = 5
    private static let environment = ["PATH": "/usr/bin:/bin"]

    static func read(service: String, account: String? = nil) async -> Outcome {
        var arguments = ["find-generic-password", "-w", "-s", service]
        if let account { arguments += ["-a", account] }
        guard
            let output = await ExternalCommand.run(
                executable, arguments: arguments, environment: environment,
                timeout: timeout)
        else { return .failed }
        if output.status == itemNotFoundStatus { return .notFound }
        guard output.succeeded,
            let text = String(data: output.data, encoding: .utf8)?.trimmingCharacters(in: .newlines), !text.isEmpty
        else { return .failed }
        return .payload(decoded(text))
    }

    /// `security -w`는 한글처럼 ASCII가 아닌 글자가 있으면 값을 16진수로 적는다. MCP 서버 이름에 있으면 이렇게 된다.
    static func decoded(_ text: String) -> String {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2), digits.allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }) else {
            return text
        }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap {
            UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)
        }
        return String(bytes: bytes, encoding: .utf8) ?? text
    }

    /// 항목이 있는지. 비밀 값은 읽지 않는다. 확인하지 못하면 nil이다.
    static func itemExists(service: String) async -> Bool? {
        guard
            let output = await ExternalCommand.run(
                executable, arguments: ["find-generic-password", "-s", service], environment: environment,
                timeout: timeout)
        else { return nil }
        if output.status == itemNotFoundStatus { return false }
        return output.succeeded ? true : nil
    }

    /// 항목의 계정 이름. 비밀 값은 읽지 않는다. 쓸 때 같은 항목을 고치려면 계정 이름이 같아야 한다.
    static func accountName(service: String) async -> String? {
        guard
            let output = await ExternalCommand.run(
                executable, arguments: ["find-generic-password", "-s", service], environment: environment,
                timeout: timeout),
            output.succeeded, let text = String(data: output.data, encoding: .utf8)
        else { return nil }
        let marker = "\"acct\"<blob>=\""
        guard let line = text.split(separator: "\n").first(where: { $0.contains(marker) }),
            let start = line.range(of: marker)?.upperBound, let end = line[start...].lastIndex(of: "\"")
        else { return nil }
        return String(line[start..<end])
    }

    /// 로그인 Keychain에 있는 Claude Code 로그인 항목 이름. `dump-keychain`을 `-d` 없이 써서 비밀 값은 풀지 않고
    /// 확인 창도 뜨지 않는다(2026-10-11 시험 항목으로 실측). 확인하지 못하면 nil이다.
    static func credentialServiceNames() async -> [String]? {
        guard
            let output = await ExternalCommand.run(
                executable, arguments: ["dump-keychain"], environment: environment, timeout: timeout),
            output.succeeded, let text = String(data: output.data, encoding: .utf8)
        else { return nil }
        let marker = "\"svce\"<blob>=\""
        let prefix = ClaudeCodeCredentialFormat.defaultKeychainService
        var names: [String] = []
        for line in text.split(separator: "\n") {
            guard let start = line.range(of: marker)?.upperBound, let end = line[start...].lastIndex(of: "\"")
            else { continue }
            let name = String(line[start..<end])
            if name.hasPrefix(prefix), !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// `security -i`는 한 줄을 4,095자까지만 읽고, 넘으면 잘린 값을 그대로 저장한다.
    private static let longestLine = 4_094

    /// 항목의 값을 바꾸는 명령. 값은 16진수로 넘긴다. 표준 입력으로 넘겨 프로세스 인자에 드러나지 않게 하고, MCP 서버의
    /// 로그인이 함께 들어 있어 한 줄을 넘을 때만 인자로 넘긴다. Claude Code도 이렇게 쓴다(2.1.358에서 확인).
    static func updateCommand(service: String, account: String, payload: String) -> (arguments: [String], input: Data?)?
    {
        guard [service, account].allSatisfy({ !$0.contains("\"") && !$0.contains("\n") }) else { return nil }
        let hex = payload.utf8.map { String(format: "%02x", $0) }.joined()
        let line = "add-generic-password -U -a \"\(account)\" -s \"\(service)\" -X \(hex)"
        guard line.utf8.count > longestLine else { return (["-i"], Data("\(line)\n".utf8)) }
        return (["add-generic-password", "-U", "-a", account, "-s", service, "-X", hex], nil)
    }

    /// 기존 항목의 값만 바꾼다. 대화형 모드의 종료 코드는 명령 성공 여부를 보장하지 않아 다시 읽어 확인한다.
    static func update(service: String, account: String, payload: String) async -> Bool {
        guard let command = updateCommand(service: service, account: account, payload: payload) else { return false }
        _ = await ExternalCommand.run(
            executable, arguments: command.arguments, environment: environment, input: command.input, timeout: timeout)
        return await read(service: service, account: account) == .payload(payload.trimmingCharacters(in: .newlines))
    }
}
