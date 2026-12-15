import Foundation

// Shared/CloudFiles.swift 是从小橘推送原样拿来的，它要用小橘推送 PushEngine.swift 里的两样东西。
// 这里只放这两样，CloudFiles.swift 不用改，以后小橘推送那边改了可以直接覆盖过来。

struct PushError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum PushEngine {
    /// 路径拆成一段段，去掉空段、「.」和「..」
    static func clean(_ p: String) -> [String] {
        p.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
