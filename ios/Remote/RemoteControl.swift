import Foundation
import UIKit

// 控制端：给另一台设备发指令（先走即时信箱，服务端没有时写云盘收件箱），等它的回执（和照片）。
// 和被控端、安卓版、scripts/遥控/遥控.py 共用同一套云盘信箱。
// 可以一条没回就接着发下一条：每条各等各的。安卓 0.11 收到慢指令会先回一句「收到了」（pending），
// 这边就知道对方收到了、在做，接着等正式的回执；做太久可以取消。
@MainActor
final class RemoteControl: ObservableObject {
    static let shared = RemoteControl()

    @Published private(set) var pending: [PendingCommand] = []

    /// 还在等回执的指令
    struct PendingCommand: Identifiable {
        let id: String
        let action: String
        let target: String
        let started: Date
        var received = false   // 对方回了「收到了」
    }

    var sending: Bool { !pending.isEmpty }
    func isPending(_ action: String) -> Bool { pending.contains { $0.action == action } }
    func isPending(_ action: String, on target: String) -> Bool { pending.contains { $0.action == action && $0.target == target } }
    func isBusy(_ target: String) -> Bool { pending.contains { $0.target == target } }

    private init() {}

    /// 演示模式（截图用）：放一条「正在执行」
    func demoPending(_ action: String, _ target: String) {
        pending.append(PendingCommand(id: "demo-\(action)", action: action, target: target,
                                      started: Date().addingTimeInterval(-6), received: true))
    }

    /// extra：别的字段原样放进指令（比如云台的 action、yaw、pitch）。
    /// 回执、失败都记进事件（EventStore）和设备状态（DeviceStore）。返回 true = 收到了对方的回执。
    /// quiet：没成功也不弹提示（自动问的，不是人点的），原因留在 quietNote。heard：拿这一条的回执。
    @discardableResult
    func send(_ action: String, to target: String,
              lens: String? = nil, seconds: Int? = nil, on: Bool? = nil, wait: TimeInterval = 90,
              extra: [String: Any] = [:], quiet: Bool = false,
              heard: (([String: Any]) -> Void)? = nil) async -> Bool {
        let s = Store.shared
        let dev = target.trimmingCharacters(in: .whitespaces)
        if Demo.on {
            try? await Task.sleep(nanoseconds: 300_000_000)
            var x = extra
            if let on { x["on"] = on }
            let r = Demo.reply(action, dev, x)
            replies[dev + "/" + action] = r
            heard?(r)
            return true
        }
        func log(_ s: String, target: String = "", action: String = "提示", outcome: ConsoleEvent.Outcome = .failed) {
            self.log(s, target: target, action: action, outcome: outcome, quiet: quiet)
        }
        guard !dev.isEmpty else { log("先选要控制的设备"); return false }
        guard !s.cloudToken.isEmpty else { log("先在设置里填小橘云盘令牌", target: dev, action: action); return false }

        // 发指令要写云盘。直接用主云盘令牌（需带写权限），不依赖「整理令牌」那个字段，省得填错。
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss-"
        let id = f.string(from: Date()) + String(UUID().uuidString.prefix(6))

        var cmd: [String: Any] = ["id": id, "do": action, "ack": true]
        for (k, v) in extra { cmd[k] = v }
        cmd["pair"] = s.pair(for: dev)
        if let lens { cmd["lens"] = lens }
        if let seconds { cmd["seconds"] = seconds }
        if let on { cmd["on"] = on }

        let inbox = "/小橘推送/遥控/\(dev)/收件/\(id).json"
        let outbox = "/小橘推送/遥控/\(dev)/回执"

        // 快路：云盘的即时信箱（内存里，长轮询，发了对方马上收到）；服务端还没有时退回到写文件。
        // 云盘连不上（家里电脑关机）：改走备用通道（ntfy.sh，加密，见 RemoteBackup）
        var viaRelay = true
        var backup: RemoteBackup.Info?
        do {
            try await cf.relaySend(RemoteBox.inbox(dev), cmd)
            await RemoteBackup.refreshOnce(dev, cf)   // 云盘好着：顺便取一下备用通道的密钥
        } catch where CloudFiles.relayMissing(error) {
            viaRelay = false
        } catch {
            guard let info = RemoteBackup.info(dev) else {
                log("发送失败：\(error.localizedDescription)。备用通道还没准备好：云盘正常时给这台设备发过一次指令，才会取到备用通道的密钥。",
                    target: dev, action: action)
                return false
            }
            do {
                try await RemoteBackup.send(info, cmd)
                backup = info
                log("云盘连不上（\(error.localizedDescription)），改走备用通道，手机切过来可能要等一会儿",
                    target: dev, action: action, outcome: .note)
            } catch {
                log("发送失败：云盘和备用通道都连不上（\(error.localizedDescription)）", target: dev, action: action); return false
            }
        }
        if !viaRelay {
            do {
                try await cf.upload(inbox, jsonData(cmd))
            } catch {
                log("发送失败：\(error.localizedDescription)", target: dev, action: action); return false
            }
        }
        let sentAt = Date()
        pending.append(PendingCommand(id: id, action: action, target: dev, started: sentAt))
        defer { pending.removeAll { $0.id == id } }

        if let info = backup {
            // 备用通道：手机发现云盘停了才开始收，多等一会儿
            let r = await RemoteBackup.wait(info, id: id, since: sentAt,
                                            deadline: Date().addingTimeInterval(wait + RemoteBackup.extraWait)) { [weak self] in
                Task { @MainActor in
                    if let self, let i = self.pending.firstIndex(where: { $0.id == id }) { self.pending[i].received = true }
                }
            }
            guard pending.contains(where: { $0.id == id }) else { return false }   // 被取消了
            if let r {
                heard?(r)
                await present(action: action, target: dev, receipt: r, cf: cf,
                              took: Date().timeIntervalSince(sentAt), via: "，走的备用通道", quiet: quiet)
                return true
            }
            log("\(label(action))：备用通道等不到回执。手机可能没开待命、没联网，或者还没升级到 0.31。", target: dev, action: action)
            DeviceStore.shared.noAnswer(dev)
            return false
        }

        // 等回执（一般最多 90 秒；模型测速要一分多钟）。对方说「收到了」以后再多等一会儿
        var deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            guard pending.contains(where: { $0.id == id }) else { return false }   // 被取消了
            var got: [[String: Any]] = []
            if viaRelay {
                let left = max(1, min(25, Int(deadline.timeIntervalSinceNow)))
                got = (try? await cf.relayWait(RemoteBox.receipt(dev, id), seconds: left)) ?? []
                if got.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            } else {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let items = (try? await cf.list(outbox, limit: 1000)) ?? []
                if let hit = items.first(where: { $0.name == "\(id).json" }),
                   let data = try? await cf.readData("\(outbox)/\(hit.name)"),
                   let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    got = [r]
                }
            }
            if let r = got.first(where: { ($0["pending"] as? Bool) != true }) {
                heard?(r)
                await present(action: action, target: dev, receipt: r, cf: cf,
                              took: Date().timeIntervalSince(sentAt), via: viaRelay ? "" : "，走的文件信箱", quiet: quiet)
                return true
            }
            if !got.isEmpty, let i = pending.firstIndex(where: { $0.id == id }), !pending[i].received {
                pending[i].received = true
                deadline = max(deadline, Date().addingTimeInterval(max(wait, 120)))
            }
        }
        log("\(label(action))：它没回话。看看那台设备开着没有、口令和名字对不对。", target: dev, action: action)
        DeviceStore.shared.noAnswer(dev)
        return false
    }

    /// 不等这条了；对方是安卓 0.11+ 的话，那边也停下来（测速、录音之类）。
    func cancel(_ p: PendingCommand) async {
        pending.removeAll { $0.id == p.id }
        log("\(label(p.action))：已取消", target: p.target, action: p.action, outcome: .note)
        let s = Store.shared
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        var cmd: [String: Any] = ["id": "cancel-" + String(UUID().uuidString.prefix(8)), "do": "cancel", "target": p.id]
        cmd["pair"] = s.pair(for: p.target)
        do { try await cf.relaySend(RemoteBox.inbox(p.target), cmd) } catch {
            if let info = RemoteBackup.info(p.target) { try? await RemoteBackup.send(info, cmd) }
        }
    }

    func label(_ action: String) -> String { Self.label(action) }

    nonisolated static func label(_ action: String) -> String {
        ["photo": "拍照", "audio": "录音", "location": "在哪里", "torch": "开关灯", "ring": "响铃",
         "info": "它怎么样", "bench": "测认人速度", "vibrate": "震动", "gimbal": "转镜头", "update": "更新",
         "video": "实时画面", "cancel": "取消", "talk": "按住说话", "提示": "提示",
         "cam_get": "看设置", "cam_set": "改设置"][action] ?? action
    }

    /// 最近一次悄悄发的没成功是为什么
    private(set) var quietNote = ""

    /// 每台设备每种指令最近一次的回执（「设备名/指令」→ 回执），监控设置页要读里面的 state
    private(set) var replies: [String: [String: Any]] = [:]
    func reply(_ action: String, from target: String) -> [String: Any]? { replies[target + "/" + action] }

    private func present(action: String, target: String, receipt: [String: Any], cf: CloudFiles,
                         took: TimeInterval, via: String, quiet: Bool) async {
        // 这不是出错：只记对方在线，不记「没成功」的事件，也不盖掉云台旁边显示的上一句
        if Self.superseded(action, receipt) {
            DeviceStore.shared.markSeen(target)
            return
        }
        replies[target + "/" + action] = receipt
        var text = (receipt["text"] as? String) ?? ""
        text += String(format: "\n（%.1f 秒%@）", took, via)
        var image: UIImage?
        var sound: (data: Data, type: String)?
        // 即时信箱：照片、录音直接放在回执里（{"name","data": base64}）；文件信箱：回执里是云盘路径
        for entry in (receipt["files"] as? [Any]) ?? [] {
            var data: Data?, name = ""
            if let o = entry as? [String: Any], let b64 = o["data"] as? String {
                data = Data(base64Encoded: b64); name = (o["name"] as? String) ?? ""
            } else if let p = entry as? String { data = (try? await cf.readData(p)) ?? nil; name = p }
            guard let data else { continue }
            let type = (name as NSString).pathExtension.lowercased()
            if ["m4a", "aac", "wav", "mp3", "amr", "3gp", "mp4", "caf"].contains(type) { if sound == nil { sound = (data, type) } }
            else if image == nil { image = UIImage(data: data) }
        }
        // 被控端说做不了（口令不对、不支持）时回执里 ok 是 false；没有这个字段的当成功
        let ok = (receipt["ok"] as? Bool) ?? true
        DeviceStore.shared.heard(from: target, action: action, text: text, image: image)
        // 打开设备页自动问的（读设置、能不能转镜头）不记事件，免得刷屏；读设置没成功的还是记一笔
        if action == "cam_get" && (ok || Self.lacks(receipt)) || action == "gimbal" && quiet { return }
        EventStore.shared.add(target: target, action: action, text: text, outcome: ok ? .ok : .failed, image: image, sound: sound)
        // 对讲接不通自己会说（App/Talk.swift）
        if !ok && !quiet && action != "talk" { Toast.shared.show("\(label(action))：\(Self.firstLine(receipt["text"] as? String ?? "没成功"))") }
    }

    /// 摇杆推着（或者另一台手机也在转）时，桥接只做最新的一下，前面的回「有新的指令，这下没转」
    nonisolated static func superseded(_ action: String, _ r: [String: Any]) -> Bool {
        action == "gimbal" && (r["ok"] as? Bool) == false && (r["text"] as? String)?.contains("有新的指令") == true
    }

    /// 对方说没有这个功能（「不支持」，或者列出它「能用的」那些）。只是没成功、没回话的不算
    nonisolated static func lacks(_ r: [String: Any]) -> Bool {
        guard (r["ok"] as? Bool) == false, let t = r["text"] as? String else { return false }
        return t.contains("不支持") || t.contains("能用的")
    }

    nonisolated static func firstLine(_ s: String) -> String { s.split(separator: "\n").first.map(String.init) ?? s }

    /// 没收到回执的情况（发不出去、等不到、取消）也记进「最近做过的」，没成功的再弹一句
    private func log(_ s: String, target: String = "", action: String = "提示", outcome: ConsoleEvent.Outcome = .failed,
                     quiet: Bool = false) {
        if quiet && outcome == .failed { quietNote = s }
        if quiet && action == "gimbal" { return }   // 摇杆一秒发好几条，不刷屏，由它自己说一次
        EventStore.shared.add(target: target, action: action, text: s, outcome: outcome, image: nil)
        guard outcome == .failed, !quiet, action != "talk" else { return }
        let name = label(action) + "："
        Toast.shared.show(action == "提示" || s.hasPrefix(name) ? s : name + s)
    }

    private func jsonData(_ obj: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }
}
