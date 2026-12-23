import XCTest
@testable import Yunkong

// 算的部分：录像列表合并、时间条停在哪儿放哪一段、用词。
@MainActor
final class LogicTests: XCTestCase {
    private let day = RecDay.start("2026-12-20")
    private func e(_ name: String, _ hour: Double, _ labels: String = "") -> MonitorEvent {
        MonitorEvent(name: name, at: day.addingTimeInterval(hour * 3600), dur: 10_000, motions: 1, video: true, uploaded: "", size: 0,
                     labels: labels, sound: false, thumb: nil)
    }

    func testMergeKeepsOlderAndDropsDeleted() {
        let old = [e("d", 12), e("c", 11), e("b", 10), e("a", 1)]
        // 新的一页只管到 10 点：c 没了 = 删掉了；a 更早，留着；后面还有没有更早的，还按以前知道的算
        let r = RemoteMonitor.merge(old: old, page: [e("e", 13), e("d", 12), e("b", 10)], older: false, hasMore: true)
        XCTAssertEqual(r.events.map(\.name), ["e", "d", "b", "a"])
        XCTAssertNil(r.more)
        // 对方说全在这页里了：别的都是删掉的
        let all = RemoteMonitor.merge(old: old, page: [e("d", 12)], older: false, hasMore: false)
        XCTAssertEqual(all.events.map(\.name), ["d"]); XCTAssertEqual(all.more, false)
        // 往前翻一页：接在后面
        let back = RemoteMonitor.merge(old: [e("d", 12)], page: [e("b", 10), e("a", 1)], older: true, hasMore: false)
        XCTAssertEqual(back.events.map(\.name), ["d", "b", "a"]); XCTAssertEqual(back.more, false)
    }

    func testBuiltInDevices() {
        let a = Device(name: "A", kind: .android), cam = Device(name: "监控", alias: "阳台", kind: .camera)
        func names(_ l: [Device], _ gone: Set<String> = [], _ first: String?) -> [String] {
            DeviceStore.withBuiltIn(l, removed: gone, first: first).map(\.name)
        }
        XCTAssertEqual(names([], [], ""), ["前门", "监控"])                 // 新装的：自带两台
        XCTAssertEqual(names([a, cam], [], ""), ["前门", "A", "监控"])      // 以前加过的：补上缺的，前门排第一
        XCTAssertEqual(names([a, cam], [], "A"), ["A", "监控", "前门"])     // 选过放大看哪台：那台排第一
        XCTAssertEqual(names([a, cam], ["前门"], nil), ["A", "监控"])       // 删掉过的不补，排好以后不再动
        XCTAssertEqual(DeviceStore.withBuiltIn([cam], removed: [], first: nil).first?.alias, "阳台")
    }

    func testPickSegment() {
        func s(_ n: String, _ h: Double) -> RecPiece { RecPiece(name: n, at: day.addingTimeInterval(h * 3600), dur: 600, path: "/x") }
        let l = [s("a", 8), s("b", 9)]
        XCTAssertEqual(Viewer.pick(l, day.addingTimeInterval(8 * 3600 + 90))?.0.name, "a")
        XCTAssertEqual(Viewer.pick(l, day.addingTimeInterval(8 * 3600 + 90))?.1 ?? 0, 90, accuracy: 0.01)
        // 空白处：后面 10 分钟里有就从那段开头，没有就是没录
        XCTAssertEqual(Viewer.pick(l, day.addingTimeInterval(9 * 3600 - 120))?.0.name, "b")
        XCTAssertNil(Viewer.pick(l, day.addingTimeInterval(8.5 * 3600)))
        XCTAssertNil(Viewer.pick(l, day.addingTimeInterval(20 * 3600)))
    }

    func testNearestVisit() {
        let l = [e("a", 8), e("b", 8.05)]
        XCTAssertEqual(Viewer.nearest(l, day.addingTimeInterval(8.03 * 3600), 600)?.name, "b")
        XCTAssertNil(Viewer.nearest(l, day.addingTimeInterval(9 * 3600), 600))
    }

    func testRunsJoin() {
        var d = RecDay()
        d.segments = [0.0, 600, 1230, 3600].map { RecPiece(name: "\($0)", at: day.addingTimeInterval($0), dur: 600, path: "") }
        XCTAssertEqual(d.runs.count, 2)
        XCTAssertEqual(d.runs.first?.to, day.addingTimeInterval(1830))
    }

    func testWords() {
        let door = Device(name: "前门", kind: .camera), room = Device(name: "A", kind: .android)
        XCTAssertEqual(e("x", 1, "人×1").what(door), "有人来过")
        XCTAssertEqual(e("x", 1, "人×1").what(room), "有人")
        XCTAssertEqual(e("x", 1, "人×1、按门铃").what(door), "有人按门铃")
        XCTAssertEqual(e("x", 1, "猫").what(room), "看见猫")
        XCTAssertEqual(e("x", 1).what(room), "有动静")
        XCTAssertEqual([e("x", 1, "人×2"), e("y", 2)].summary, "来人 1 次，动静 1 次")
        XCTAssertEqual(Format.howLong(38_000), "38 秒")
        XCTAssertEqual(Format.howLong(65_000), "1 分 5 秒")
        XCTAssertEqual(Format.howLong(300), "")
    }

    func testGimbalStep() {
        let door = GimbalJog.args(Device(name: "前门", kind: .camera), x: -1, y: 0, step: .small)
        XCTAssertEqual(door["action"] as? String, "turn"); XCTAssertEqual(door["yaw"] as? Double, -5)
        let om = GimbalJog.args(Device(name: "V", kind: .iphone), x: 0, y: 1, step: .medium)
        XCTAssertEqual(om["action"] as? String, "move"); XCTAssertEqual(om["ms"] as? Int, 500)
    }
}
