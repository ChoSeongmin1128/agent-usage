import Foundation

/// 로그인을 실어 보내는 요청에 쓴다. 공용 세션은 요청 헤더까지 캐시 파일에 남길 수 있다.
nonisolated enum PrivateSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
}
