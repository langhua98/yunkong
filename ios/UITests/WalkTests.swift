import XCTest

// 自动点一遍（演示模式，假设备、假录像）：首页 → 看录像 → 回到现在 → 拖时间条 → 转镜头 → 设置 → 全屏 → 动态。
// 看的是「点了以后页面对不对」，好不好看由截图管（scripts/screens.sh）。
@MainActor
final class WalkTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-demo", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    }

    private func open(_ more: String...) { app.launchArguments += more; app.launch() }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func see(_ e: XCUIElement, _ what: String, _ seconds: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: seconds), "没出现：\(what)\n\(app.debugDescription.prefix(6000))", file: file, line: line)
    }

    private func gone(_ e: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let x = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: 10), .completed, "没消失：\(what)", file: file, line: line)
    }

    /// 点「存到相册」，真的存进去了才会说「存到相册了」。跑之前已经允许过往相册里加（见 ios.yml），
    /// 在自己电脑上跑没先允许的，框弹出来就点允许：模拟器忙的时候，这个框要几十秒到五分钟才出来
    private func saveToAlbum() {
        let b = app.buttons["存到相册"], done = app.staticTexts["存到相册了"]
        see(b, "存到相册")
        b.tap()
        let ask = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons
            .matching(NSPredicate(format: "label IN %@", ["允许", "好", "Allow", "OK", "Allow Access"])).firstMatch
        for _ in 0..<4 {
            if done.waitForExistence(timeout: 12) { return }
            if ask.exists { ask.tap() }
        }
        see(done, "真的存进相册")
    }

    /// 推着摇杆不放 secs 秒：右、上为正
    private func shove(_ x: CGFloat, _ y: CGFloat, _ secs: TimeInterval, _ way: String, file: StaticString = #filePath, line: UInt = #line) {
        let stick = any("转镜头的摇杆")
        let a = stick.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), b = stick.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + x * 0.3, dy: 0.5 - y * 0.3))
        a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .fast, thenHoldForDuration: secs)
        let said = stick.value as? String ?? ""
        let turns = Int(said.replacingOccurrences(of: "往\(way)转了 ", with: "").replacingOccurrences(of: " 下", with: "")) ?? 0
        XCTAssertGreaterThanOrEqual(turns, 2, "推着不放要一直转：\(said)", file: file, line: line)
    }

    /// 等它停稳：读到设置以后各行高低会变，没停就点会点空
    private func still(_ e: XCUIElement) {
        var last = CGRect.null
        for _ in 0..<20 {
            let f = e.frame
            if f == last { return }
            last = f
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// 首页：每台一个小窗；点小窗进去控制；点今天的卡片放那一次；回到现在；回首页
    func testHomeToRecordingAndBack() {
        open()
        see(any("win-前门"), "前门的小窗", 60)
        XCTAssertTrue(any("win-监控").exists && any("win-A").exists, "三台都要有小窗")
        XCTAssertGreaterThan(any("win-前门").frame.width, any("win-A").frame.width * 1.8, "三台的时候第一个占一整行")
        XCTAssertFalse(app.buttons["按住说话"].exists, "首页上没有控制按钮")
        any("win-监控").tap()
        see(any("stage-live"), "点小窗进去看")
        see(app.navigationBars["阳台"], "进的是点的那一台")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        see(any("event-door-1024"), "今天来的人")
        any("event-door-1024").tap()
        see(any("stage-past"), "录像")
        see(app.buttons["分享"], "分享")
        saveToAlbum()
        app.buttons["回到现在"].tap()
        see(any("stage-live"), "现在的画面")
        see(app.buttons["按住说话"], "按住说话")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        see(any("win-前门"), "回到首页")
        XCTAssertTrue(app.tabBars.buttons["家里"].waitForExistence(timeout: 5), "回到首页要有下面的标签")
    }

    /// 时间条：往回拖就放以前的，拖到最右回到现在
    func testTimeline() {
        open("-screen", "device")
        let bar = any("timeline")
        see(bar, "时间条", 60)
        XCTAssertEqual(bar.value as? String, "现在")
        func drag(_ from: CGFloat, _ to: CGFloat) {
            let a = bar.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5)), b = bar.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
            a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        drag(0.3, 0.7)
        see(any("stage-past"), "拖回去以后放录像")
        XCTAssertNotEqual(bar.value as? String, "现在")
        drag(0.9, 0.1)
        see(any("stage-live"), "拖到最右回到现在")
        XCTAssertEqual(bar.value as? String, "现在")
    }

    /// 按钮：转镜头、按住说话、补光灯、截图、别的日子
    func testButtons() {
        open("-screen", "device")
        see(app.buttons["按住说话"], "按住说话", 60)
        app.buttons["转镜头"].tap()
        let stick = any("转镜头的摇杆")
        see(stick, "摇杆")
        XCTAssertFalse(app.buttons["回中"].exists, "门铃没有回中")
        shove(-1, 0, 1.6, "左")
        shove(0, 1, 1, "上")
        see(app.buttons["按住说话"], "上下推的时候页面不跟着滚")
        app.buttons["转镜头"].tap()
        gone(stick, "摇杆")
        app.buttons["按住说话"].press(forDuration: 1.5)
        see(app.buttons["按住说话"], "松手以后还在")
        app.buttons["补光灯"].tap()
        XCTAssertTrue(app.buttons["补光灯"].wait(for: \.isSelected, toEqual: true, timeout: 8), "补光灯要亮起来")
        app.buttons["截图"].firstMatch.tap()
        see(app.staticTexts["截图存到相册了"], "说一声存好了")
        any("other-days").tap()
        see(app.staticTexts["昨天"].firstMatch, "昨天")
        any("event-door-1024").tap()
        see(any("stage-past"), "点卡片放录像")
        app.buttons["删掉"].tap()
        let sure = app.buttons.matching(NSPredicate(format: "label == '删掉' AND identifier != 'trash'")).firstMatch
        see(sure, "确认删掉")
        see(app.staticTexts["删掉这一次的 3 段？"].firstMatch, "说明几段一起删")
        see(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '回收站'")).firstMatch, "说明删掉以后去哪儿")
        sure.tap()
        see(any("stage-live"), "删掉以后回到现在")
        gone(any("event-door-1024"), "删掉的那张卡片")
    }

    /// 云台监控：能看、能转、有补光灯和翻转；没有录像、声音、说话、1080P，不摆没用的按钮
    func testOnlyLive() {
        open("-screen", "only")
        see(app.staticTexts["这台只有实时画面，没有录像"], "说一声没有录像", 60)
        see(app.buttons["截图"].firstMatch, "截图")
        see(app.buttons["补光灯"].firstMatch, "补光灯")
        app.buttons["补光灯"].firstMatch.tap()
        XCTAssertTrue(app.buttons["补光灯"].firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 8), "补光灯要亮起来")
        for t in ["按住说话", "静音", "打开声音"] { XCTAssertFalse(app.buttons[t].exists, "不该有：\(t)") }
        XCTAssertFalse(any("timeline").exists, "不该有时间条")
        app.buttons["转镜头"].tap()
        see(any("转镜头的摇杆"), "摇杆")
        shove(1, 0, 1.6, "右")
        see(app.buttons["回中"], "回中")
        app.buttons["回中"].tap()
        app.navigationBars.buttons["设置"].firstMatch.tap()
        see(app.navigationBars["云台监控的设置"], "它的设置")
        see(app.switches.containing(NSPredicate(format: "label CONTAINS '画面翻转'")).firstMatch, "画面翻转")
        XCTAssertFalse(app.buttons["录像"].exists, "不该有录像设置")
        for t in ["1080P", "亮度"] {
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", t)).firstMatch.exists, "不该有：\(t)")
        }
        app.buttons.containing(NSPredicate(format: "label CONTAINS '检查镜头转动'")).firstMatch.tap()
        see(app.buttons["开始"], "自检前先问一声")
    }

    /// 录像一直开着：原来关着的自己打开，录像设置里没有开关
    func testAlwaysRecording() {
        open("-screen", "rec")
        see(app.staticTexts["录像刚打开，有人来过会列在这里"], "录像自己打开了", 60)
        see(any("timeline"), "时间条")
        app.navigationBars.buttons["设置"].firstMatch.tap()
        see(app.navigationBars["云台监控的设置"], "它的设置")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '录像'")).firstMatch
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        row.tap()
        see(app.navigationBars["录像设置"], "录像设置")
        see(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '全天录像' AND label CONTAINS '正在录'")).firstMatch, "全天录像正在录")
        for t in ["录像", "有动静", "夜视"] {
            XCTAssertFalse(app.switches.containing(NSPredicate(format: "label CONTAINS %@", t)).firstMatch.exists, "不该有开关：\(t)")
        }
    }

    /// 这台的设置：开关、滑块、看哪些地方
    func testDeviceSettings() {
        open("-screen", "set")
        let s = app.switches.containing(NSPredicate(format: "label CONTAINS '有人来就录'")).firstMatch
        see(s, "有人来就录", 60)
        still(s)
        let was = s.value as? String
        s.switches.firstMatch.exists ? s.switches.firstMatch.tap() : s.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let x = expectation(for: NSPredicate(format: "value != %@", was ?? ""), evaluatedWith: s)
        XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: 8), .completed, "开关没变：\(was ?? "?") → \(s.value as? String ?? "?")，位置 \(s.frame)\n\(app.debugDescription.prefix(6000))")
        app.buttons.containing(NSPredicate(format: "label CONTAINS '看哪些地方'")).firstMatch.tap()
        see(app.navigationBars["看哪些地方"], "看哪些地方")
        app.buttons["保存"].tap()
        see(app.navigationBars["前门的设置"], "存好以后回到设置")
    }

    /// 全屏：横过来，退出以后竖回来
    func testFullScreen() {
        open("-screen", "device")
        see(app.buttons["全屏看"], "全屏按钮", 60)
        app.buttons["全屏看"].tap()
        see(app.buttons["退出全屏"], "全屏")
        XCTAssertTrue(app.wait(for: \.isWide, toEqual: true, timeout: 10), "全屏要横过来")
        // 4 秒不碰，按钮自己收起来；点一下画面再出来
        gone(app.buttons["退出全屏"], "全屏的按钮")
        for _ in 0..<5 where !any("timeline").exists {
            let x = app.buttons["退出全屏"]
            if !x.exists { at(app.frame.width / 2, app.frame.height / 2).tap() }
            if x.waitForExistence(timeout: 2) { let f = x.frame; at(f.midX, f.midY).tap() }
            _ = any("timeline").waitForExistence(timeout: 3)
        }
        see(any("timeline"), "回到设备页")
        XCTAssertTrue(app.wait(for: \.isWide, toEqual: false, timeout: 10), "退出全屏要竖回来")
    }

    /// 动态：点一张卡片进去看；设置：最近做过的
    func testFeedAndSettings() {
        open("-screen", "feed")
        see(any("event-door-1024"), "动态里有人来的大图", 60)
        XCTAssertTrue(any("event-door-1024").label.contains("3 段"), "同一次的几段并成一张：\(any("event-door-1024").label)")
        // 光线、树影收着，点一下才列
        for _ in 0..<6 where !any("fold").isHittable { app.swipeUp() }
        XCTAssertFalse(any("event-door-m05").exists, "别的动静先收着")
        any("fold").tap()
        see(any("event-door-m05"), "点开以后列出来")
        any("fold").tap()
        gone(any("event-door-m05"), "收起来以后")
        for _ in 0..<6 where !any("event-door-1024").isHittable { app.swipeDown() }
        any("event-door-1024").tap()
        see(any("stage-past"), "点进去放录像")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        see(app.tabBars.buttons["设置"], "标签")
        app.tabBars.buttons["设置"].tap()
        see(app.navigationBars["设置"], "设置页")
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS '最近做过的'")).firstMatch
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        row.tap()
        see(app.navigationBars["最近做过的"], "最近做过的")
    }
}

extension XCUIElement {
    @objc var isWide: Bool { frame.width > frame.height }
}
