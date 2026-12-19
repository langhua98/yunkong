import SwiftUI
import UIKit

// 实时画面（全屏，深色，打开就转横屏）：画面铺满，控制条浮在上面（iOS 26 是液态玻璃）。
// 和控制台小图、设备页大画面看的是同一路（LiveHub），进出全屏画面不断。
// 点一下画面藏起 / 显示控制条，两指捏合放大、拖动，双击还原。
// 上面：关闭、设备名、「直播」和时长、画面数据开关；下面：声音、手电 / 夜视、截图、换镜头、设置。
struct LiveView: View {
    let device: Device
    @EnvironmentObject var devices: DeviceStore
    @ObservedObject var video: RemoteVideo
    @Environment(\.dismiss) private var dismiss

    @AppStorage("liveFps") private var fps = 10
    @AppStorage("liveWidth") private var width = 480
    @AppStorage("liveQuality") private var quality = 50.0
    @AppStorage("liveSound") private var sound = true
    @AppStorage("liveLens") private var lens = "back"
    @AppStorage("remoteVideoCompat") private var compat = false
    @AppStorage("remoteVideoFlip") private var flip = false
    @AppStorage("remoteVideoStamp") private var stamp = true

    @State private var exposure = 0.0
    @State private var zoom = 0.0
    @State private var torch = false
    @State private var chrome = true
    @State private var showStats = Demo.on
    @State private var settings = false
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var startedAt = Date()
    @State private var flash = false
    @State private var toast = ""
    @State private var holding = false
    @State private var landscape = true

    private var isCamera: Bool { device.kind == .camera }
    /// 前门门铃：灯是补光灯，开关走桥接的 torch 指令（门铃会重启编码器，画面顿一下）
    private var isBell: Bool { isCamera && CamSettings.isBell(device.name) }
    private var frame: UIImage? { Demo.on ? Demo.liveFrame(device) : video.frame }
    private var isLive: Bool { frame != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            picture
            if flash { Color.white.ignoresSafeArea().allowsHitTesting(false) }
            if chrome { controls.transition(.opacity) }
            if !toast.isEmpty {
                Text(toast)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .glass(Capsule())
                    .transition(.scale.combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .onAppear {
            torch = devices.status[device.name]?.torch == true
            start()
        }
        .onDisappear { finish() }
        .sheet(isPresented: $settings) { settingsSheet }
    }

    // MARK: 画面

    private var picture: some View {
        ZStack {
            if let img = frame {
                Image(uiImage: img)
                    .resizable().scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
            } else {
                VStack(spacing: 16) {
                    if video.running || Demo.on {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        Image(systemName: "video.slash.fill").font(.system(size: 40)).foregroundStyle(.white.opacity(0.6))
                    }
                    Text(video.note.isEmpty ? "正在连接…" : video.note)
                        .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                    if !video.running && !Demo.on {
                        Button("重新连接") { Haptics.tap(); restart() }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                .padding(32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(magnify.simultaneously(with: pan))
        .onTapGesture(count: 2) { withAnimation(.snappy) { resetZoom() } }
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } }
        .ignoresSafeArea()
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { v in scale = min(max(baseScale * v.magnification, 1), 6) }
            .onEnded { _ in
                baseScale = scale
                if scale < 1.05 { withAnimation(.snappy) { resetZoom() } }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { v in
                guard scale > 1.05 else { return }
                offset = CGSize(width: baseOffset.width + v.translation.width, height: baseOffset.height + v.translation.height)
            }
            .onEnded { _ in baseOffset = offset }
    }

    private func resetZoom() {
        scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero
    }

    // MARK: 浮在上面的控制

    private var controls: some View {
        VStack(spacing: 12) {
            topBar
            if showStats {
                HStack { statsCard; Spacer() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if scale > 1.05 {
                Text(String(format: "%.1f×  ·  双击还原", scale))
                    .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glass(Capsule())
            }
            if !video.tip.isEmpty {
                Text(video.tip)
                    .font(.footnote).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            bottomBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            GlassCircleButton(symbol: "xmark", label: "关闭") { dismiss() }
            VStack(alignment: .leading, spacing: 4) {
                Text(device.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                HStack(spacing: 8) {
                    livePill
                    TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                        Text(elapsed(ctx.date))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .glass(Capsule())
            Spacer()
            GlassCircleButton(symbol: "chart.bar.xaxis", label: "画面数据", active: showStats) {
                withAnimation(.snappy) { showStats.toggle() }
            }
            GlassCircleButton(symbol: landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                              label: landscape ? "转竖屏" : "转横屏") {
                landscape.toggle()
                Orientation.set(landscape ? .landscape : .portrait, rotate: landscape ? .landscapeRight : .portrait)
            }
        }
    }

    private var livePill: some View {
        HStack(spacing: 4) {
            Image(systemName: "circle.fill").font(.system(size: 6))
                .symbolEffect(.pulse, isActive: isLive)
            Text(isLive ? "直播" : "连接中")
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(isLive ? Color(uiColor: .systemRed) : Color(uiColor: .systemGray), in: Capsule())
    }

    private func elapsed(_ now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(startedAt)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// 画面数据（像控制台的监视窗）
    private var statsCard: some View {
        let rows: [(String, String)] = Demo.on
            ? [("线路", "Wi-Fi 直连"), ("编码", "H.264"), ("帧率", "14 帧/秒"), ("码率", "512 kbps"), ("缓冲", "180 ms")]
            : [("线路", video.route.isEmpty ? "—" : video.route),
               ("编码", video.codec.isEmpty ? "—" : video.codec),
               ("帧率", "\(video.fps) 帧/秒"),
               ("码率", video.kbps > 0 ? "\(video.kbps) kbps" : "—"),
               ("缓冲", video.bufferMs > 0 ? "\(video.bufferMs) ms" : (sound ? "—" : "没开声音"))]
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { item in
                GridRow {
                    Text(item.element.0).foregroundStyle(.white.opacity(0.6))
                    Text(item.element.1).foregroundStyle(.white)
                }
            }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 14).padding(.vertical, 12)
        .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var bottomBar: some View {
        HStack(spacing: 2) {
            if sound {
                barButton(video.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", video.muted ? "打开声音" : "静音") {
                    video.muted.toggle()
                }
            } else {
                barButton("speaker.slash", isCamera ? "开声音" : "开声音（会重新连接）") { sound = true; applySound() }
            }
            if isBell {
                barButton(torch ? "lightbulb.max.fill" : "lightbulb", "补光灯", on: torch, onColor: Color(uiColor: .systemYellow)) {
                    bellTorch()
                }
            } else {
                barButton(isCamera ? "moon.stars.fill" : (torch ? "flashlight.on.fill" : "flashlight.off.fill"),
                          isCamera ? "夜视" : "手电", on: torch, onColor: isCamera ? Color(uiColor: .systemIndigo) : Color(uiColor: .systemYellow),
                          disabled: !isCamera && lens == "front") {
                    torch.toggle()
                    if video.running {
                        video.adjust(["torch": torch])
                    } else if !Demo.on {
                        let on = torch
                        Task { await RemoteControl.shared.send("torch", to: device.name, on: on) }
                    }
                    devices.setTorch(torch, for: device.name)
                    show(torch ? (isCamera ? "夜视红外开了" : "手电开了") : (isCamera ? "夜视红外关了" : "手电关了"))
                }
            }
            barButton("camera.viewfinder", "截图", big: true) { capture() }
            if !isCamera {
                barButton("arrow.triangle.2.circlepath.camera", "换镜头") {
                    lens = lens == "back" ? "front" : "back"
                    if lens == "front" { torch = false }
                    video.adjust(["lens": lens])
                }
            }
            barButton("slider.horizontal.3", "画面设置") { settings = true }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .glass(Capsule())
    }

    private func barButton(_ symbol: String, _ label: String, on: Bool = false, onColor: Color = .white,
                           big: Bool = false, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap(); action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: big ? 24 : 19, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(width: big ? 60 : 52, height: big ? 60 : 52)
                .background { if on { Circle().fill(onColor) } }
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .accessibilityLabel(label)
    }

    // MARK: 设置（底部弹出）

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                if isCamera {
                    Section {
                        Toggle("声音", isOn: soundBinding)
                    } footer: {
                        Text("监控的清晰度和帧率是固定的（1280×720，大约 14 帧/秒）。")
                    }
                } else {
                    Section("镜头") {
                        Picker("镜头", selection: $lens) {
                            Text("后置").tag("back")
                            Text("前置").tag("front")
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: lens) {
                            if lens == "front" { torch = false }
                            video.adjust(["lens": lens])
                        }
                    }
                    Section("画面") {
                        Picker("清晰度", selection: $width) {
                            ForEach([320, 480, 640, 960], id: \.self) { w in Text(widthName(w)).tag(w) }
                        }
                        .onChange(of: width) { video.adjust(["width": width]) }
                        slider("画质", "\(Int(quality))", $quality, 20...85, 5) { video.adjust(["quality": Int(quality)]) }
                        Stepper("帧率 \(fps) 帧/秒", value: $fps, in: 1...15)
                            .onChange(of: fps) { video.adjust(["fps": fps]) }
                        slider("亮度", exposure == 0 ? "自动" : String(format: "%+.1f", exposure), $exposure, -1...1, 0.1) {
                            video.adjust(["exposure": exposure])
                        }
                        slider("变焦", "\(Int(zoom * 100))%", $zoom, 0...1, 0.05) { video.adjust(["zoom": zoom]) }
                    }
                    Section("显示") {
                        Toggle("上下翻转", isOn: $flip).onChange(of: flip) { video.adjust(["flip": flip]) }
                        Toggle("印日期时间", isOn: $stamp).onChange(of: stamp) { video.adjust(["stamp": stamp]) }
                    }
                    Section {
                        Toggle("声音", isOn: soundBinding)
                        Toggle("兼容模式（JPEG）", isOn: $compat)
                            .onChange(of: compat) { video.adjust(["codec": compat ? "jpeg" : "h264"]) }
                    } footer: {
                        Text("声音和画面同步，按网络情况自动缓冲 0.1～0.6 秒，改了会重新连接（监控不用）。兼容模式费流量、没那么流畅，H.264 画面不对时才用。")
                    }
                }
            }
            .navigationTitle("画面设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var soundBinding: Binding<Bool> {
        Binding(get: { sound }, set: { v in sound = v; applySound() })
    }

    private func widthName(_ w: Int) -> String { [320: "流畅", 480: "标准", 640: "高清", 960: "超清"][w] ?? "\(w)" }

    private func slider(_ title: String, _ value: String, _ v: Binding<Double>, _ range: ClosedRange<Double>,
                        _ step: Double, _ done: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(value).foregroundStyle(Theme.muted).monospacedDigit()
            }
            Slider(value: v, in: range, step: step) { editing in if !editing { done() } }
        }
    }

    // MARK: 开始、结束、截图

    private func start() {
        startedAt = Date()
        Orientation.set(.landscape, rotate: .landscapeRight)
        guard !Demo.on, !holding else { return }
        holding = true
        LiveHub.shared.acquire(device, .full)
    }

    private func restart() {
        guard !Demo.on else { return }
        LiveHub.shared.restart(device, sound: sound)
    }

    /// 开关声音（监控不用重新连）
    private func applySound() {
        guard !Demo.on else { return }
        LiveHub.shared.setSound(device, sound)
    }

    private func finish() {
        Orientation.set(.portrait, rotate: .portrait)
        if holding { holding = false; LiveHub.shared.release(device, .full) }
    }

    private func capture() {
        guard let img = frame else { show("还没有画面"); return }
        Haptics.medium()
        flash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { withAnimation(.easeOut(duration: 0.3)) { flash = false } }
        if !Demo.on {
            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
            devices.setSnapshot(img, for: device.name)
            EventStore.shared.add(target: device.name, action: "video", text: "实时画面截图（已存到相册）", outcome: .ok, image: img)
        }
        show("已存到相册")
    }

    /// 门铃的补光灯：发给桥接，回 ok 才算开 / 关了；切完画面会断 2～3 秒，桥接会重新叫门铃推流
    private func bellTorch() {
        guard !Demo.on else { torch.toggle(); return }
        let on = !torch
        let rc = RemoteControl.shared
        guard !rc.isPending("torch", on: device.name) else { return }
        show(on ? "正在开补光灯…" : "正在关补光灯…")
        Task {
            guard await rc.send("torch", to: device.name, on: on, wait: 30),
                  (rc.reply("torch", from: device.name)?["ok"] as? Bool) ?? true else {
                show("补光灯没切成，看「记录」里桥接回的话")
                return
            }
            torch = on
            devices.setTorch(on, for: device.name)
            let text = (rc.reply("torch", from: device.name)?["text"] as? String) ?? ""
            if text.contains("下次") {
                show(text.split(separator: "\n").first.map(String.init) ?? text)
            } else {
                video.expectBlip()
                show(on ? "补光灯开了，画面会顿一下" : "补光灯关了，画面会顿一下")
            }
        }
    }

    private func show(_ s: String) {
        withAnimation(.snappy) { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if toast == s { withAnimation(.easeOut) { toast = "" } }
        }
    }
}
