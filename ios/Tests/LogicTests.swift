import AVFoundation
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

    func testVisits() {
        let door = Device(name: "前门", kind: .camera), min = 1.0 / 60
        // 隔不到 3 分钟的几段算一次；旁边的动静并进来，远的自己算；最该看的是认出人的那段
        let l = Visit.group(door, [e("m1", 10 - 2 * min), e("p1", 10, "人×1"), e("p2", 10 + 2 * min, "人×1"), e("m2", 10 + 4 * min),
                                   e("m3", 12), e("m4", 12 + 1 * min), e("cat", 13, "猫")])
        XCTAssertEqual(l.map(\.event.name), ["cat", "m3", "p1"])
        XCTAssertEqual(l.last?.all.map(\.name), ["m1", "p1", "p2", "m2"])
        XCTAssertEqual(l.last?.length, "4 段"); XCTAssertEqual(l.first?.length, "10 秒")
        // 一整天动个不停，也不能把来过的两个人并成一次
        let busy = (0..<200).map { e("t\($0)", 8 + Double($0) * 2 * min) } + [e("a", 9, "人×1"), e("b", 14, "人×1")]
        XCTAssertEqual(Visit.group(door, busy).filter(\.event.isPerson).map(\.event.name), ["b", "a"])
        XCTAssertTrue(Visit.group(door, []).isEmpty)
    }

    func testParsePictures() {
        let dot = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { $0.fill(CGRect(x: 0, y: 0, width: 2, height: 2)) }
        let l = RemoteMonitor.parse([["name": "a", "thumb": "/小橘推送/遥控/监控/录像/动静/20261223/101500.jpg"],
                                     ["name": "b", "thumb": dot.jpegData(compressionQuality: 0.8)!.base64EncodedString(), "person": true], ["name": "c", "person": false]])
        XCTAssertNil(l[0].thumb); XCTAssertTrue(l[0].pic.hasSuffix("101500.jpg"))   // 监控给的是云盘路径
        XCTAssertNotNil(l[1].thumb); XCTAssertEqual(l[1].pic, ""); XCTAssertEqual(l[1].person, true)
        XCTAssertEqual(l[2].person, false); XCTAssertNil(l[0].person)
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
        XCTAssertEqual(Visit.group(door, [e("x", 1, "人×2"), e("y", 2)]).summary, "来人 1 次，动静 1 次")
        // 只是热感应：说「可能」；家里电脑看过画面的，按它说的
        var pir = e("x", 1, "门口有人（人体感应）")
        XCTAssertEqual(pir.what(door), "可能有人来"); XCTAssertTrue(pir.isPerson)
        pir.person = false
        XCTAssertEqual(pir.what(door), "有动静"); XCTAssertFalse(pir.isKnown)
        pir.person = true
        XCTAssertEqual(pir.what(door), "有人来过")
        XCTAssertEqual(Format.howLong(38_000), "38 秒")
        XCTAssertEqual(Format.howLong(65_000), "1 分 5 秒")
        XCTAssertEqual(Format.howLong(300), "")
    }

    /// 只有实时画面的摄像头：没有录像、没有灯；没说自己有什么的（原来的监控）当它都有
    func testOnlyLive() {
        XCTAssertTrue(RemoteControl.lacks(["ok": false, "text": "这台不支持云台"]))
        XCTAssertTrue(RemoteControl.lacks(["ok": false, "text": "不认识的指令，能用的：video、info"]))
        XCTAssertFalse(RemoteControl.lacks(["ok": false, "text": "云台转动还在接入中"]))   // 以后会有的，不记成没有
        XCTAssertFalse(RemoteControl.lacks(["ok": true, "text": "不支持的参数没用上"]))
        let d = UserDefaults.standard, bare = Device(name: "测试只有画面", kind: .camera), old = Device(name: "测试老监控", kind: .camera)
        defer { for k in ["cam.features.测试只有画面", "cam.norecord.测试只有画面"] { d.removeObject(forKey: k) } }
        d.set(["info"], forKey: "cam.features.测试只有画面"); d.set(true, forKey: "cam.norecord.测试只有画面")
        XCTAssertFalse(bare.records); XCTAssertFalse(bare.hasLamp)
        XCTAssertTrue(old.records); XCTAssertTrue(old.hasLamp)
        XCTAssertTrue(Device(name: "A", kind: .android).records); XCTAssertFalse(Device(name: "V", kind: .iphone).records)
    }

    /// 云台监控的回中、自检；回执里带的状态
    @MainActor func testCenter() {
        let d = UserDefaults.standard, cams = CamStore.shared
        let cam = Device(name: "测试能转", kind: .camera), bell = Device(name: "测试门铃", kind: .camera), still = Device(name: "测试不能转", kind: .camera)
        defer { for n in ["测试能转", "测试门铃", "测试不能转"] { d.removeObject(forKey: "cam.features." + n); d.removeObject(forKey: "gimbal.supported." + n) } }
        d.set(["info", "torch", "flip"], forKey: "cam.features.测试能转"); d.set(true, forKey: "gimbal.supported.测试能转")
        d.set(["torch", "quality", "settings"], forKey: "cam.features.测试门铃"); d.set(true, forKey: "gimbal.supported.测试门铃")
        d.set(["info"], forKey: "cam.features.测试不能转")
        XCTAssertEqual(cam.lamp.name, "补光灯"); XCTAssertEqual(bell.lamp.name, "补光灯")
        XCTAssertEqual(Device(name: "测试没报功能", kind: .camera).lamp.name, "夜视")
        XCTAssertTrue(cam.hasLamp); XCTAssertFalse(cams.of(cam.name).has("quality"))   // 没报 quality 就没有 1080P
        XCTAssertTrue(cams.offers(cam, "center")); XCTAssertTrue(cams.offers(cam, "selfcheck"))
        XCTAssertFalse(cams.offers(bell, "center")); XCTAssertTrue(cams.offers(bell, "selfcheck"))
        XCTAssertFalse(cams.offers(still, "center")); XCTAssertFalse(cams.offers(still, "selfcheck"))
        cams.heard(cam.name, "center", ["ok": false, "text": "正在转，等一下"])
        XCTAssertTrue(cams.offers(cam, "center"))
        cams.heard(cam.name, "center", ["ok": false, "text": "不支持"])
        XCTAssertFalse(cams.offers(cam, "center")); XCTAssertTrue(cams.offers(cam, "selfcheck"))
        XCTAssertEqual(CamStore.told(["ok": true, "flip": true], "flip"), true)
        XCTAssertEqual(CamStore.told(["ok": true, "state": ["night": false]], "night"), false)
        XCTAssertNil(CamStore.told(["ok": true, "text": "好了"], "flip"))
    }

    /// 存相册前：看开头认格式、后缀不对的改过来、换个壳还是好的
    func testClipFile() async throws {
        let made = await Demo.clip()
        let f = try XCTUnwrap(made)
        XCTAssertEqual(ClipSaver.kind(f), "mp4")
        let odd = f.deletingPathExtension().appendingPathExtension("mov")
        try? FileManager.default.removeItem(at: odd)
        try FileManager.default.copyItem(at: f, to: odd)
        let fixed = await ClipSaver.file(odd)
        XCTAssertEqual(fixed?.pathExtension, "mp4")
        let again = await ClipSaver.convert(f, AVAssetExportPresetPassthrough)
        XCTAssertEqual(again.flatMap { ClipSaver.kind($0) }, "mp4")
        let text = f.deletingPathExtension().appendingPathExtension("txt")
        try Data("不是录像，只是一句话".utf8).write(to: text)
        XCTAssertNil(ClipSaver.kind(text))
        let junk = await ClipSaver.convert(text, AVAssetExportPresetPassthrough)
        XCTAssertNil(junk)
    }

    /// 摇杆：推着一小步一小步接着发，推得多连着转、推得轻一下一下，松手踩一脚刹车
    func testStick() {
        func run(_ s: StickPlan.Style, _ x: Double, _ y: Double, _ secs: Double, flying: Int = 0, pace: StickPlan.Pace = .init()) -> [StickPlan.Move] {
            var p = StickPlan(style: s, pace: pace), out: [StickPlan.Move] = []
            p.aim(x, y, at: 100)
            for i in 1...max(1, Int(secs * 20)) { if let m = p.next(at: 100 + Double(i) * 0.05, flying: flying) { out.append(m) } }
            if let m = p.release(at: 100.01 + secs, flying: flying) { out.append(m) }
            XCTAssertNil(p.next(at: 200, flying: 0))   // 松手以后没有了
            return out
        }
        let door = run(.bell, -1, 0, 3)
        XCTAssertTrue((7...9).contains(door.count), "\(door)"); XCTAssertTrue(door.dropLast().allSatisfy { $0 == .yaw(-10) }, "\(door)")
        XCTAssertEqual(door.last, .yaw(-1))   // 门铃没有「停」：发个 1 度的顶掉排着的
        let soft = run(.bell, 0, 0.25, 3)
        XCTAssertTrue((4...6).contains(soft.count), "\(soft)"); XCTAssertTrue(soft.dropLast().allSatisfy { $0 == .pitch(5) }, "\(soft)")
        let cam = run(.cam, 1, 0, 3)
        XCTAssertEqual(cam.last, .stop); XCTAssertTrue((8...11).contains(cam.count), "\(cam)"); XCTAssertEqual(cam.first, .yaw(5))
        XCTAssertGreaterThan(cam.count, run(.cam, 0.3, 0, 3).count + 3)
        var pace = StickPlan.Pace()
        for _ in 0..<12 { pace.heard(.yaw(5), done: true, took: 1) }   // 都转了：越发越快，不会快过 0.15 秒
        XCTAssertLessThan(pace.at(5), 0.2); XCTAssertGreaterThanOrEqual(pace.at(5), 0.15); XCTAssertEqual(pace.at(10), 0.42)
        XCTAssertGreaterThan(run(.cam, 1, 0, 3, pace: pace).count, cam.count + 4)
        for _ in 0..<12 { pace.heard(.yaw(5), done: false, took: 1) }   // 老被顶掉：慢下来
        XCTAssertGreaterThan(pace.at(5), 0.4)
        XCTAssertEqual(run(.cam, 0.8, 0, 0.05), [.yaw(5)])       // 轻轻一拨：转一小步，不发停
        XCTAssertEqual(run(.cam, 0.1, 0.1, 2), [])               // 没推开
        XCTAssertEqual(run(.bell, 1, 0, 2, flying: 6), [])       // 路上已经有 6 条
        // 长连接上说的：右、上为正，推到底 100
        XCTAssertEqual([UInt8](DriveLink.packet(-1, 0.5, 0x0102)), [9, 1, 156, 50, 0, 0, 0, 0, 0, 0, 1, 2])
        var held = StickPlan(style: .cam)
        held.aim(0, -1, at: 1)
        XCTAssertEqual(held.vector.y, -1, accuracy: 0.001); XCTAssertEqual(held.vector.x, 0)
        held.aim(0.1, 0.1, at: 2)
        XCTAssertEqual(held.vector.y, 0)
        let slant = run(.bell, -0.7, -0.7, 3)
        XCTAssertTrue(slant.contains(.yaw(-10)) && slant.contains(.pitch(-10)), "\(slant)")
        XCTAssertFalse(run(.bell, 1, 0.2, 2).contains { if case .pitch = $0 { return true }; return false })   // 偏一点点不带上下
        XCTAssertEqual(run(.om, 0, 1, 0.4, flying: 0).first, .run(yaw: 0, pitch: 30))
        XCTAssertEqual(run(.om, 0, 1, 2, flying: 1), [])
        XCTAssertEqual(StickPlan.Move.yaw(-5).args["action"] as? String, "turn")
        XCTAssertTrue(RemoteControl.superseded("gimbal", ["ok": false, "text": "有新的指令，这下没转"]))
    }

    /// 录像一直开着：哪几个开关关着；在录还是停了
    func testKeepRecording() {
        XCTAssertEqual(RecKeeper.off(["continuous": false, "motion": false]), ["continuous", "motion"])
        XCTAssertEqual(RecKeeper.off(["continuous": true, "motion": false]), ["motion"])
        XCTAssertEqual(RecKeeper.off(["continuous": true]), [])   // 没说的不算关着
        XCTAssertEqual(RecKeeper.state(["recording": true]), .on)
        XCTAssertEqual(RecKeeper.state(["recording": false]), .on)
        XCTAssertEqual(RecKeeper.state(["recording": false, "why_not": "相机连不上"]), .stopped("相机连不上"))
        XCTAssertEqual(RecKeeper.state(["recording": true, "why_not": "相机连不上"]), .on)
    }
}
