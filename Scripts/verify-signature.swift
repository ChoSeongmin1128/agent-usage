// verify-signature.swift <공개 키> (<서명> <파일>)...
// Sparkle이 앱에서 하는 것처럼 공개 키만으로 서명을 확인한다.
import CryptoKit
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 3, arguments.count % 2 == 1, let raw = Data(base64Encoded: arguments[0]),
    let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
else { fatalError("공개 키와 서명, 파일이 필요합니다") }
for index in stride(from: 1, to: arguments.count, by: 2) {
    guard let signature = Data(base64Encoded: arguments[index]),
        let data = FileManager.default.contents(atPath: arguments[index + 1]),
        key.isValidSignature(signature, for: data)
    else {
        print("서명이 앱의 공개 키와 맞지 않습니다: \(arguments[index + 1])")
        exit(1)
    }
}
