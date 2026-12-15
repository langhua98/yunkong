import SwiftUI
import UIKit

// 事件：发出去的每条指令的结果（回执、失败、取消），带照片。存在手机上，最多留 300 条。

struct ConsoleEvent: Codable, Identifiable, Hashable {
    enum Outcome: String, Codable { case ok, failed, note }

    var id = UUID()
    var date: Date
    var target: String
    var action: String
    var text: String
    var outcome: Outcome
    var hasImage: Bool

    var symbol: String {
        if outcome == .failed { return "exclamationmark.triangle.fill" }
        return Self.symbol(action)
    }

    var tint: Color {
        switch outcome {
        case .failed: return Theme.warning
        case .note: return Color(uiColor: .systemGray)
        case .ok: return Self.tint(action)
        }
    }

    static func symbol(_ action: String) -> String {
        ["photo": "camera.fill", "audio": "mic.fill", "location": "location.fill", "torch": "flashlight.on.fill",
         "ring": "bell.fill", "info": "info.circle.fill", "bench": "speedometer", "vibrate": "iphone.radiowaves.left.and.right",
         "gimbal": "move.3d", "update": "arrow.down.circle.fill", "video": "video.fill", "cancel": "xmark.circle.fill"][action]
            ?? "bubble.left.fill"
    }

    static func tint(_ action: String) -> Color {
        switch action {
        case "photo", "video": return Color(uiColor: .systemBlue)
        case "audio": return Color(uiColor: .systemPink)
        case "location": return Color(uiColor: .systemGreen)
        case "torch": return Color(uiColor: .systemYellow)
        case "ring", "vibrate": return Color(uiColor: .systemOrange)
        case "gimbal": return Color(uiColor: .systemPurple)
        case "update", "bench": return Color(uiColor: .systemTeal)
        default: return Color(uiColor: .systemGray)
        }
    }

    /// 第一行（列表里只显示开头）
    var summary: String {
        text.split(separator: "\n").first.map(String.init) ?? text
    }
}

@MainActor
final class EventStore: ObservableObject {
    static let shared = EventStore()
    static let limit = 300

    @Published private(set) var events: [ConsoleEvent] = []
    private var images: [UUID: UIImage] = [:]
    private let persist: Bool

    private init() {
        if Demo.on {
            persist = false
            let (e, imgs) = Demo.events()
            events = e; images = imgs
            return
        }
        persist = true
        if let d = try? Data(contentsOf: Self.listURL),
           let list = try? JSONDecoder().decode([ConsoleEvent].self, from: d) {
            events = list
        }
    }

    func list(for target: String?) -> [ConsoleEvent] {
        guard let target else { return events }
        return events.filter { $0.target == target }
    }

    func add(target: String, action: String, text: String, outcome: ConsoleEvent.Outcome, image: UIImage?) {
        let e = ConsoleEvent(date: Date(), target: target, action: action, text: text, outcome: outcome, hasImage: image != nil)
        if let image {
            images[e.id] = image
            if persist {
                let url = imageURL(e.id)
                let small = DeviceStore.shrink(image, maxSide: 1600)
                Task.detached { try? small.jpegData(compressionQuality: 0.85)?.write(to: url) }
            }
        }
        events.insert(e, at: 0)
        if events.count > Self.limit {
            for old in events[Self.limit...] { drop(old) }
            events.removeLast(events.count - Self.limit)
        }
        save()
    }

    func image(_ e: ConsoleEvent) -> UIImage? {
        guard e.hasImage else { return nil }
        if let i = images[e.id] { return i }
        let i = UIImage(contentsOfFile: imageURL(e.id).path)
        images[e.id] = i
        return i
    }

    func delete(_ e: ConsoleEvent) {
        events.removeAll { $0.id == e.id }
        drop(e)
        save()
    }

    /// target 是 nil：全部清掉
    func clear(_ target: String?) {
        for e in list(for: target) { drop(e) }
        events.removeAll { target == nil || $0.target == target }
        save()
    }

    private func drop(_ e: ConsoleEvent) {
        images[e.id] = nil
        if persist, e.hasImage { try? FileManager.default.removeItem(at: imageURL(e.id)) }
    }

    private static var listURL: URL { Storage.root.appendingPathComponent("events.json") }
    private func imageURL(_ id: UUID) -> URL { Storage.folder("events").appendingPathComponent(id.uuidString + ".jpg") }

    private func save() {
        guard persist, let d = try? JSONEncoder().encode(events) else { return }
        try? d.write(to: Self.listURL, options: .atomic)
    }
}
