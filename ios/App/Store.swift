import Foundation
import Security
import SwiftUI

// 设置：云盘地址存 UserDefaults，令牌和配对口令存钥匙串。
// 字段名和小橘推送（meta-work src/xiaoju-push/App/Store.swift）一样，云控代码（Remote/）不用改。
// 钥匙串用自己的 service，和小橘推送分开：两个 App 可以同时装，令牌要在这里再填一次。
enum Keychain {
    private static let service = "com.langhua98.xiaoju.yunkong"

    static func read(_ key: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func write(_ key: String, _ value: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

final class Store: ObservableObject {
    static let shared = Store()
    static let defaultCloudURL = "https://node.tail823dbd.ts.net"

    /// 小橘云盘地址，空着 = 默认（家里电脑）
    @Published var cloudURL: String { didSet { UserDefaults.standard.set(cloudURL, forKey: "cloudURL") } }
    /// xa_ 令牌（要有上传权限：实时画面要连直播通道、回执要读文件）
    @Published var cloudToken: String { didSet { Keychain.write("cloudToken", cloudToken) } }
    /// 配对口令，要和被控端一样；空着 = 0
    @Published var remotePair: String { didSet { Keychain.write("remotePair", remotePair) } }
    /// 控制哪台：法莉娅是 A～D，别的填名字（比如家里电脑接的监控叫「监控」）
    @Published var remoteTarget: String { didSet { UserDefaults.standard.set(remoteTarget, forKey: "remoteTarget") } }

    var ready: Bool { !cloudToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init() {
        let d = UserDefaults.standard
        cloudURL = d.string(forKey: "cloudURL") ?? Store.defaultCloudURL
        cloudToken = Keychain.read("cloudToken")
        remotePair = Keychain.read("remotePair")
        remoteTarget = d.string(forKey: "remoteTarget") ?? ""
    }
}
