#!/usr/bin/env swift

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import Vision

let bundleID = "com.xiaomi.hyperConnect"
let version = "0.4.0"
let riskyWords = [
    "发送", "发布", "删除", "移除", "支付", "付款", "购买", "下单", "转账", "提交",
    "关注", "取消关注", "点赞", "评论",
    "交易", "买入", "卖出", "撤单",
    "send", "post", "publish", "delete", "remove", "pay", "purchase", "buy", "transfer", "submit",
    "follow", "unfollow", "like", "comment", "trade", "sell", "cancel order",
]

struct HarnessError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Window: Codable {
    let id: UInt32
    let pid: Int32
    let name: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }
}

struct TextBox: Codable {
    let text: String
    let confidence: Float
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct StateResult: Codable {
    let state: String
    let reason: String
    let visibleText: [String]
}

struct WaitTextResult: Codable {
    let matched: Bool
    let query: String
    let seconds: Double
    let matches: [TextBox]
}

struct ActionResult: Codable {
    let action: String
    let stable: Bool
    let screenChanged: Bool
    let seconds: Double
    let settlingChangedPixelRatio: Double
    let actionChangedPixelRatio: Double
}

struct VisionSnapshot: Codable {
    let path: String
    let width: Int
    let height: Int
    let bytes: Int
    let quality: Double
    let windowWidth: Double
    let windowHeight: Double
    let tapScaleX: Double
    let tapScaleY: Double
}

struct PixelSize: Equatable {
    let width: Int
    let height: Int
}

func fail(_ message: String) throws -> Never { throw HarnessError(message: message) }

func runningApp() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
}

func windows() -> [Window] {
    guard let pid = runningApp()?.processIdentifier else { return [] }
    let raw = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
    ) as? [[String: Any]] ?? []

    return raw.compactMap { item in
        guard (item[kCGWindowOwnerPID as String] as? Int32) == pid,
              (item[kCGWindowLayer as String] as? Int) == 0,
              let id = item[kCGWindowNumber as String] as? UInt32,
              let bounds = item[kCGWindowBounds as String] as? [String: Any],
              let x = bounds["X"] as? Double,
              let y = bounds["Y"] as? Double,
              let width = bounds["Width"] as? Double,
              let height = bounds["Height"] as? Double,
              width >= 150, height >= 250 else { return nil }
        return Window(
            id: id, pid: pid,
            name: item[kCGWindowName as String] as? String ?? "",
            x: x, y: y, width: width, height: height
        )
    }
}

func phoneWindows() -> [Window] {
    let all = windows()
    let appName = runningApp()?.localizedName ?? ""
    let candidates = all.filter { $0.name != appName }
    return candidates.isEmpty ? all.sorted { $0.width * $0.height < $1.width * $1.height } : candidates
}

func selectedWindow(_ requestedID: UInt32?) throws -> Window {
    let all = windows()
    if let requestedID {
        guard let match = all.first(where: { $0.id == requestedID }) else {
            try fail("找不到窗口 \(requestedID)。先运行 xiaomi-harness windows 查看窗口。")
        }
        return match
    }
    guard let first = phoneWindows().first else {
        try fail("找不到小米手机窗口。请先打开“小米互联服务”的妙享桌面。")
    }
    return first
}

func refreshed(_ window: Window) throws -> Window {
    guard let current = windows().first(where: { $0.id == window.id }) else {
        try fail("手机窗口已关闭或被隐藏。请重新打开妙享桌面。")
    }
    return current
}

func capture(_ window: Window, to output: URL) throws {
    try FileManager.default.createDirectory(
        at: output.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try? FileManager.default.removeItem(at: output)

    let process = Process()
    let errors = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-o", "-l", String(window.id), output.path]
    process.standardError = errors
    try process.run()
    process.waitUntilExit()

    let errorText = String(
        data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8
    )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard process.terminationStatus == 0, size > 1_000 else {
        try fail("截取手机窗口失败。请给当前终端开启“屏幕与系统音频录制”权限。\(errorText.isEmpty ? "" : " \(errorText)")")
    }
}

func fittedSize(width: Int, height: Int, maxWidth: Int) -> PixelSize {
    guard width > maxWidth else { return PixelSize(width: width, height: height) }
    return PixelSize(
        width: maxWidth,
        height: max(1, Int((Double(height) * Double(maxWidth) / Double(width)).rounded()))
    )
}

func compressJPEG(
    _ sourceURL: URL, to outputURL: URL, maxWidth: Int, quality: Double
) throws -> (width: Int, height: Int, bytes: Int) {
    guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
          let sourceImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        try fail("无法读取截图 \(sourceURL.path)。")
    }
    let size = fittedSize(
        width: sourceImage.width, height: sourceImage.height, maxWidth: maxWidth
    )
    let image: CGImage
    if size == PixelSize(width: sourceImage.width, height: sourceImage.height) {
        image = sourceImage
    } else {
        guard let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { try fail("无法缩放视觉截图。") }
        context.interpolationQuality = .high
        context.draw(sourceImage, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        guard let resized = context.makeImage() else { try fail("无法生成视觉截图。") }
        image = resized
    }

    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try? FileManager.default.removeItem(at: outputURL)
    guard let destination = CGImageDestinationCreateWithURL(
        outputURL as CFURL, "public.jpeg" as CFString, 1, nil
    ) else { try fail("无法创建 JPEG 文件 \(outputURL.path)。") }
    CGImageDestinationAddImage(
        destination, image,
        [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    )
    guard CGImageDestinationFinalize(destination) else {
        try fail("写入 JPEG 文件失败：\(outputURL.path)。")
    }
    let bytes = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard bytes > 0 else { try fail("视觉截图为空：\(outputURL.path)。") }
    return (size.width, size.height, bytes)
}

func visionSnapshot(
    _ window: Window, to output: URL, maxWidth: Int, quality: Double
) throws -> VisionSnapshot {
    let source = temporaryPNG()
    defer { try? FileManager.default.removeItem(at: source) }
    try capture(window, to: source)
    let result = try compressJPEG(source, to: output, maxWidth: maxWidth, quality: quality)
    return VisionSnapshot(
        path: output.path, width: result.width, height: result.height,
        bytes: result.bytes, quality: quality,
        windowWidth: window.width, windowHeight: window.height,
        tapScaleX: window.width / Double(result.width),
        tapScaleY: window.height / Double(result.height)
    )
}

func temporaryPNG() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("xiaomi-harness-\(UUID().uuidString).png")
}

func recognize(_ window: Window, minimumConfidence: Float = 0.3) throws -> [TextBox] {
    let url = temporaryPNG()
    defer { try? FileManager.default.removeItem(at: url) }
    try capture(window, to: url)

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(url: url).perform([request])

    return (request.results ?? []).compactMap { observation in
        guard let candidate = observation.topCandidates(1).first,
              candidate.confidence >= minimumConfidence else { return nil }
        let box = observation.boundingBox
        return TextBox(
            text: candidate.string,
            confidence: candidate.confidence,
            x: (box.midX * window.width * 10).rounded() / 10,
            y: ((1 - box.midY) * window.height * 10).rounded() / 10,
            width: (box.width * window.width * 10).rounded() / 10,
            height: (box.height * window.height * 10).rounded() / 10
        )
    }
}

func textMatches(_ box: TextBox, query: String, exact: Bool) -> Bool {
    exact ? box.text.compare(query, options: .caseInsensitive) == .orderedSame
          : box.text.localizedCaseInsensitiveContains(query)
}

func matchingText(
    _ boxes: [TextBox], query: String, exact: Bool = false
) -> [TextBox] {
    boxes.filter { textMatches($0, query: query, exact: exact) }
}

func isRisky(_ text: String) -> Bool {
    let normalized = text.lowercased()
    return riskyWords.contains { normalized.contains($0) }
}

func riskyText(atX x: Double, y: Double, in boxes: [TextBox]) -> TextBox? {
    boxes.first {
        isRisky($0.text)
        && abs($0.x - x) <= max($0.width / 2 + 20, 35)
        && abs($0.y - y) <= max($0.height / 2 + 20, 35)
    }
}

func classifyVisibleText(_ text: [String]) -> StateResult {
    let joined = text.joined(separator: " ").lowercased()
    let disconnected = [
        "连接已断开", "设备离线", "device offline",
    ]
    let connectionContext = ["与本机连接相同", "在附近", "wi-fi 或热点", "妙享桌面"]
    let connectionFailure = ["连接失败", "无法连接", "重新连接", "connection failed", "reconnect"]
    let locked = [
        "紧急呼叫", "输入密码", "输入 pin", "滑动解锁",
        "emergency call", "enter password", "enter pin", "swipe to unlock",
    ]
    let protected = [
        "隐私保护", "暂不支持显示或录屏", "受保护的内容",
        "privacy protection", "can't capture", "protected content",
    ]
    if let marker = disconnected.first(where: { joined.contains($0) }) {
        return StateResult(state: "blocked", reason: "发现断连提示：\(marker)", visibleText: text)
    }
    if let marker = connectionFailure.first(where: { joined.contains($0) }),
       connectionContext.contains(where: { joined.contains($0) }) {
        return StateResult(state: "blocked", reason: "小米互联连接失败：\(marker)", visibleText: text)
    }
    if ["正在连接", "connecting"].contains(where: { joined.contains($0) }),
       let context = connectionContext.first(where: { joined.contains($0) }) {
        return StateResult(state: "connecting", reason: "手机仍在连接：\(context)", visibleText: text)
    }
    if let marker = locked.first(where: { joined.contains($0) }) {
        return StateResult(state: "locked", reason: "发现锁屏提示：\(marker)", visibleText: text)
    }
    if let marker = protected.first(where: { joined.contains($0) }) {
        return StateResult(state: "protected", reason: "发现隐私保护提示：\(marker)", visibleText: text)
    }
    return StateResult(state: "ready", reason: "手机画面可读取", visibleText: text)
}

func screenState(_ window: Window) throws -> StateResult {
    classifyVisibleText(try recognize(window, minimumConfidence: 0.3).map(\.text))
}

func requireReady(_ window: Window, force: Bool = false) throws {
    if force { return }
    let state = try screenState(window)
    guard state.state == "ready" else {
        try fail("手机状态为 \(state.state)：\(state.reason)。如已确认画面安全，可显式添加 --force。")
    }
}

func activate() throws {
    guard let app = runningApp() else {
        try fail("小米互联服务未运行。")
    }
    app.activate(options: .activateAllWindows)
    Thread.sleep(forTimeInterval: 0.25)
}

func point(in window: Window, x: Double, y: Double) throws -> CGPoint {
    guard x >= 0, y >= 0, x <= window.width, y <= window.height else {
        try fail("坐标 (\(x), \(y)) 超出手机窗口 \(Int(window.width))×\(Int(window.height))。")
    }
    return CGPoint(x: window.x + x, y: window.y + y)
}

func postMouse(_ type: CGEventType, at point: CGPoint) {
    CGEvent(
        mouseEventSource: nil, mouseType: type,
        mouseCursorPosition: point, mouseButton: .left
    )?.post(tap: .cghidEventTap)
}

func tap(_ window: Window, x: Double, y: Double) throws {
    try activate()
    let current = try refreshed(window)
    let target = try point(
        in: current,
        x: x * current.width / window.width,
        y: y * current.height / window.height
    )
    postMouse(.mouseMoved, at: target)
    Thread.sleep(forTimeInterval: 0.08)
    postMouse(.leftMouseDown, at: target)
    Thread.sleep(forTimeInterval: 0.06)
    postMouse(.leftMouseUp, at: target)
}

func longPress(_ window: Window, x: Double, y: Double, duration: Double = 0.8) throws {
    try activate()
    let current = try refreshed(window)
    let target = try point(
        in: current,
        x: x * current.width / window.width,
        y: y * current.height / window.height
    )
    postMouse(.mouseMoved, at: target)
    Thread.sleep(forTimeInterval: 0.08)
    postMouse(.leftMouseDown, at: target)
    Thread.sleep(forTimeInterval: duration)
    postMouse(.leftMouseUp, at: target)
}

func drag(_ window: Window, from: CGPoint, to: CGPoint, duration: Double = 0.18) throws {
    try activate()
    let current = try refreshed(window)
    let start = try point(
        in: current,
        x: from.x * current.width / window.width,
        y: from.y * current.height / window.height
    )
    let end = try point(
        in: current,
        x: to.x * current.width / window.width,
        y: to.y * current.height / window.height
    )
    postMouse(.mouseMoved, at: start)
    Thread.sleep(forTimeInterval: 0.05)
    postMouse(.leftMouseDown, at: start)
    let steps = 10
    for step in 1...steps {
        let amount = Double(step) / Double(steps)
        postMouse(.leftMouseDragged, at: CGPoint(
            x: start.x + (end.x - start.x) * amount,
            y: start.y + (end.y - start.y) * amount
        ))
        Thread.sleep(forTimeInterval: duration / Double(steps))
    }
    postMouse(.leftMouseUp, at: end)
}

func scroll(_ window: Window, amount: Int) throws {
    let distance = min(max(Double(abs(amount)), 160), window.height * 0.65)
    let center = CGPoint(x: window.width / 2, y: window.height / 2)
    let delta = amount < 0 ? -distance / 2 : distance / 2
    try drag(
        window,
        from: CGPoint(x: center.x, y: center.y - delta),
        to: CGPoint(x: center.x, y: center.y + delta),
        duration: 0.22
    )
}

let keyCodes: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49,
    "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "1": 18, "2": 19, "3": 20, "4": 21, "5": 23,
    "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5,
    "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
    "j": 38, "k": 40, "n": 45, "m": 46,
]

func press(_ combo: String, window: Window? = nil) throws {
    let parts = combo.lowercased().split(separator: "+").map(String.init)
    guard let name = parts.last, let code = keyCodes[name] else {
        try fail("不支持按键 \(combo)。可用：\(keyCodes.keys.sorted().joined(separator: ", "))")
    }
    var flags: CGEventFlags = []
    for modifier in parts.dropLast() {
        switch modifier {
        case "cmd", "command": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "option", "alt": flags.insert(.maskAlternate)
        case "control", "ctrl": flags.insert(.maskControl)
        default: try fail("不支持修饰键 \(modifier)。")
        }
    }
    try activate()
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        if let window {
            event?.postToPid(window.pid)
        } else {
            event?.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.03)
    }
}

func navigate(_ destination: String, window: Window) throws {
    let shortcut: String, fallback: (Double, Double)
    switch destination {
    case "back": (shortcut, fallback) = ("cmd+1", (0.71, 0.97))
    case "home": (shortcut, fallback) = ("cmd+2", (0.50, 0.97))
    case "recents": (shortcut, fallback) = ("cmd+3", (0.29, 0.97))
    default: try fail("导航目标必须是 back/home/recents。")
    }

    let before = temporaryPNG()
    let after = temporaryPNG()
    defer {
        try? FileManager.default.removeItem(at: before)
        try? FileManager.default.removeItem(at: after)
    }
    try capture(window, to: before)
    try press(shortcut, window: window)
    Thread.sleep(forTimeInterval: 0.7)
    try capture(try refreshed(window), to: after)

    // Xiaomi shortcuts can be ignored when another HyperConnect window owns focus.
    // This device uses Android's three-button navigation bar, so retry there only
    // when the shortcut made no visible change.
    if try changedPixelRatio(before, after) < 0.005 {
        try tap(window, x: window.width * fallback.0, y: window.height * fallback.1)
    }
}

struct PasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        }
    }

    func restore(_ pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restored = items.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
    }
}

func typeText(_ text: String, syncDelay: Double = 3.0) throws {
    try activate()
    let pasteboard = NSPasteboard.general
    let snapshot = PasteboardSnapshot(pasteboard)
    defer { snapshot.restore(pasteboard) }
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    // ponytail: Xiaomi's cross-device clipboard is asynchronous; keep this
    // calibration knob because immediate Cmd+V pastes the phone's old clipboard.
    Thread.sleep(forTimeInterval: syncDelay)

    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down) // V
        event?.flags = .maskCommand
        event?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.08)
    }
    Thread.sleep(forTimeInterval: 1.0)
}

func changedPixelRatio(_ firstURL: URL, _ secondURL: URL) throws -> Double {
    func image(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            try fail("无法读取截图 \(url.path)。")
        }
        return image
    }

    let first = try image(firstURL)
    let second = try image(secondURL)
    guard first.width == second.width, first.height == second.height else { return 1 }

    let width = first.width, height = first.height
    let bytesPerRow = width * 4
    var a = [UInt8](repeating: 0, count: bytesPerRow * height)
    var b = [UInt8](repeating: 0, count: bytesPerRow * height)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let contextA = CGContext(
        data: &a, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmap
    ), let contextB = CGContext(
        data: &b, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmap
    ) else { try fail("无法比较截图。") }
    contextA.draw(first, in: CGRect(x: 0, y: 0, width: width, height: height))
    contextB.draw(second, in: CGRect(x: 0, y: 0, width: width, height: height))

    var changed = 0, sampled = 0
    for y in stride(from: 0, to: height, by: 4) {
        for x in stride(from: 0, to: width, by: 4) {
            let i = y * bytesPerRow + x * 4
            let delta = abs(Int(a[i]) - Int(b[i]))
                      + abs(Int(a[i + 1]) - Int(b[i + 1]))
                      + abs(Int(a[i + 2]) - Int(b[i + 2]))
            if delta > 45 { changed += 1 }
            sampled += 1
        }
    }
    return Double(changed) / Double(sampled)
}

func waitStable(
    _ window: Window, timeout: Double = 6, changedThreshold: Double = 0.02
) throws -> (Bool, Double, Double) {
    let start = Date()
    var previous: URL?
    var identical = 0
    var lastRatio = 1.0
    defer { if let previous { try? FileManager.default.removeItem(at: previous) } }
    while Date().timeIntervalSince(start) < timeout {
        let url = temporaryPNG()
        try capture(window, to: url)
        if let previous {
            lastRatio = try changedPixelRatio(previous, url)
            identical = lastRatio < changedThreshold ? identical + 1 : 0
            try? FileManager.default.removeItem(at: previous)
        }
        if identical >= 1 {
            try? FileManager.default.removeItem(at: url)
            return (true, Date().timeIntervalSince(start), lastRatio)
        }
        previous = url
        Thread.sleep(forTimeInterval: 0.45)
    }
    return (false, Date().timeIntervalSince(start), lastRatio)
}

func waitForText(
    _ window: Window, query: String, exact: Bool = false,
    timeout: Double = 8, interval: Double = 0.5, untilGone: Bool = false
) throws -> WaitTextResult {
    let start = Date()
    var lastMatches: [TextBox] = []
    repeat {
        let current = try refreshed(window)
        lastMatches = matchingText(
            try recognize(current), query: query, exact: exact
        )
        let satisfied = untilGone ? lastMatches.isEmpty : !lastMatches.isEmpty
        if satisfied {
            return WaitTextResult(
                matched: true, query: query,
                seconds: (Date().timeIntervalSince(start) * 100).rounded() / 100,
                matches: lastMatches
            )
        }
        Thread.sleep(forTimeInterval: interval)
    } while Date().timeIntervalSince(start) < timeout

    return WaitTextResult(
        matched: false, query: query,
        seconds: (Date().timeIntervalSince(start) * 100).rounded() / 100,
        matches: lastMatches
    )
}

func actionBaseline(_ shouldCapture: Bool, window: Window) throws -> URL? {
    guard shouldCapture else { return nil }
    let url = temporaryPNG()
    try capture(window, to: url)
    return url
}

func settleAction(
    _ action: String, window: Window, timeout: Double, baseline: URL?
) throws -> ActionResult {
    defer { if let baseline { try? FileManager.default.removeItem(at: baseline) } }
    let result = try waitStable(try refreshed(window), timeout: timeout)
    var actionRatio = 0.0
    if let baseline {
        let final = temporaryPNG()
        defer { try? FileManager.default.removeItem(at: final) }
        try capture(try refreshed(window), to: final)
        actionRatio = try changedPixelRatio(baseline, final)
    }
    return ActionResult(
        action: action, stable: result.0, screenChanged: actionRatio >= 0.005,
        seconds: (result.1 * 100).rounded() / 100,
        settlingChangedPixelRatio: (result.2 * 100_000).rounded() / 100_000,
        actionChangedPixelRatio: (actionRatio * 100_000).rounded() / 100_000
    )
}

func assertSelfTest() throws {
    let sample = [
        TextBox(text: "设置", confidence: 1, x: 10, y: 20, width: 30, height: 10),
        TextBox(text: "System Settings", confidence: 1, x: 10, y: 40, width: 60, height: 10),
    ]
    assert(matchingText(sample, query: "设置").count == 1)
    assert(matchingText(sample, query: "settings").count == 1)
    assert(matchingText(sample, query: "set", exact: true).isEmpty)
    assert(keyCodes["1"] == 18 && keyCodes["3"] == 20)
    assert(fittedSize(width: 364, height: 829, maxWidth: 720) == PixelSize(width: 364, height: 829))
    assert(fittedSize(width: 1080, height: 2400, maxWidth: 720) == PixelSize(width: 720, height: 1600))
    assert(isRisky("确认删除") && isRisky("Send now") && isRisky("买入") && !isRisky("设置"))
    assert(riskyText(atX: 10, y: 20, in: sample) == nil)
    assert(classifyVisibleText([
        "正在连接", "请确保 Xiaomi 13 Ultra 在附近", "与本机连接相同 Wi-Fi 或热点",
    ]).state == "connecting")
    assert(classifyVisibleText(["无法访问此网站", "www.google.com 无法连接"]).state == "ready")
    assert(classifyVisibleText(["隐私保护", "暂不支持显示或录屏"]).state == "protected")
    print("[PASS] 文本匹配、状态边界、视觉缩放、导航键码和参数逻辑")
}

func json<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(data: try encoder.encode(value), encoding: .utf8)!)
}

func option(_ name: String, in args: inout [String]) throws -> String? {
    guard let index = args.firstIndex(of: name) else { return nil }
    guard index + 1 < args.count else { try fail("\(name) 缺少参数。") }
    let value = args[index + 1]
    args.removeSubrange(index...(index + 1))
    return value
}

func flag(_ name: String, in args: inout [String]) -> Bool {
    guard let index = args.firstIndex(of: name) else { return false }
    args.remove(at: index)
    return true
}

let usage = """
用法：
  xiaomi-harness doctor
  xiaomi-harness version
  xiaomi-harness windows
  xiaomi-harness info [--window-id ID]
  xiaomi-harness screenshot [路径|--output 路径] [--window-id ID]
  xiaomi-harness vision-screenshot [路径|--output 路径] [--max-width 720] [--quality 0.6]
  xiaomi-harness ocr [--min-confidence 0.3] [--window-id ID]
  xiaomi-harness state [--window-id ID]
  xiaomi-harness find-text 文字 [--exact] [--window-id ID]
  xiaomi-harness wait-text 文字 [--timeout 8] [--gone] [--window-id ID]
  xiaomi-harness tap X Y [--wait] [--force] [--confirm-risk] [--window-id ID]
  xiaomi-harness tap-text 文字 [--exact] [--index N] [--wait] [--force] [--confirm-risk]
  xiaomi-harness long-press X Y [--duration 0.8] [--force]
  xiaomi-harness swipe up|down|left|right --experimental [--distance 0.45] [--wait] [--force]
  xiaomi-harness scroll up|down [--amount 420] [--wait] [--force]
  xiaomi-harness open-app App名称 [--wait] [--force]
  xiaomi-harness type "文字" [--sync-delay 3] [--wait] [--force]
  xiaomi-harness press return|tab|space|delete|escape|left|right|up|down|cmd+1 [--force] [--confirm-risk]
  xiaomi-harness back|home|recents [--wait]
  xiaomi-harness wait-stable [--timeout 6] [--changed-threshold 0.02] [--window-id ID]
  xiaomi-harness self-test

坐标均相对于手机画面左上角；先用 ocr 获取可点击坐标。
视觉目标无法靠 OCR 判断时，使用 vision-screenshot，再将 JPEG 作为图像输入交给 Agent。
普通输入命令会拒绝连接中、锁屏、断连和隐私保护页面；仅在确认安全后使用 --force。
发送、发布、删除、支付、交易等文字按钮还需要 --confirm-risk，且必须先征得用户同意。
"""

struct Info: Codable {
    let bundleID: String
    let backend: String
    let accessibility: Bool
    let screenRecording: Bool
    let window: Window
}

struct StableResult: Codable { let stable: Bool; let seconds: Double; let changedPixelRatio: Double }

func main() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else { print(usage); return }
    args.removeFirst()

    let requestedID: UInt32?
    if let raw = try option("--window-id", in: &args) {
        guard let value = UInt32(raw) else { try fail("无效窗口 ID：\(raw)") }
        requestedID = value
    } else {
        requestedID = nil
    }

    switch command {
    case "help", "-h", "--help":
        print(usage)

    case "version", "--version":
        print("xiaomi-harness \(version)")

    case "doctor":
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
        let running = runningApp() != nil
        let screen = CGPreflightScreenCaptureAccess()
        let input = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        let found = !phoneWindows().isEmpty
        let checks = [
            ("小米互联服务已安装", installed),
            ("小米互联服务正在运行", running),
            ("屏幕录制权限", screen),
            ("辅助功能与输入权限", input),
            ("找到手机窗口", found),
        ]
        for (label, ok) in checks { print("[\(ok ? "PASS" : "FAIL")] \(label)") }
        if !checks.allSatisfy({ $0.1 }) { throw HarnessError(message: "doctor 检查未通过。") }
        let window = try selectedWindow(requestedID)
        let boxes = try recognize(window)
        print("[PASS] 截图与 Vision OCR（\(boxes.count) 个文本框）")

    case "windows":
        try json(windows())

    case "info":
        let window = try selectedWindow(requestedID)
        try json(Info(
            bundleID: bundleID, backend: "screencapture + Vision + CGEvent",
            accessibility: AXIsProcessTrusted() && CGPreflightPostEventAccess(),
            screenRecording: CGPreflightScreenCaptureAccess(), window: window
        ))

    case "screenshot":
        let window = try selectedWindow(requestedID)
        let output = try option("--output", in: &args)
        guard output == nil || args.isEmpty else {
            try fail("screenshot 只能使用一个输出路径。")
        }
        guard args.count <= 1 else { try fail("screenshot 只能使用一个输出路径。") }
        let rawPath = output ?? args.first ?? FileManager.default.currentDirectoryPath + "/xiaomi-screen.png"
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        try capture(window, to: url)
        print(url.path)

    case "vision-screenshot":
        let window = try selectedWindow(requestedID)
        let maxWidth = Int(try option("--max-width", in: &args) ?? "720") ?? 720
        let quality = Double(try option("--quality", in: &args) ?? "0.6") ?? 0.6
        guard maxWidth >= 160, maxWidth <= 4096 else {
            try fail("max-width 必须在 160 到 4096 之间。")
        }
        guard quality >= 0.1, quality <= 1 else {
            try fail("quality 必须在 0.1 到 1 之间。")
        }
        let output = try option("--output", in: &args)
        guard output == nil || args.isEmpty else {
            try fail("vision-screenshot 只能使用一个输出路径。")
        }
        guard args.count <= 1 else {
            try fail("vision-screenshot 只能使用一个输出路径。")
        }
        let rawPath = output ?? args.first ?? temporaryPNG()
            .deletingPathExtension().appendingPathExtension("jpg").path
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        try json(visionSnapshot(
            window, to: url, maxWidth: maxWidth, quality: quality
        ))

    case "ocr":
        let minimum = Float(try option("--min-confidence", in: &args) ?? "0.3") ?? 0.3
        try json(recognize(try selectedWindow(requestedID), minimumConfidence: minimum))

    case "state":
        try json(screenState(try selectedWindow(requestedID)))

    case "find-text":
        let exact = flag("--exact", in: &args)
        let query = args.joined(separator: " ")
        guard !query.isEmpty else { try fail("find-text 缺少文字。") }
        let boxes = try recognize(try selectedWindow(requestedID))
        try json(matchingText(boxes, query: query, exact: exact))

    case "wait-text":
        let exact = flag("--exact", in: &args)
        let gone = flag("--gone", in: &args)
        let timeout = Double(try option("--timeout", in: &args) ?? "8") ?? 8
        let interval = Double(try option("--interval", in: &args) ?? "0.5") ?? 0.5
        let query = args.joined(separator: " ")
        guard !query.isEmpty else { try fail("wait-text 缺少文字。") }
        let result = try waitForText(
            try selectedWindow(requestedID), query: query, exact: exact,
            timeout: timeout, interval: interval, untilGone: gone
        )
        try json(result)
        if !result.matched { exit(2) }

    case "tap":
        let force = flag("--force", in: &args)
        let confirmRisk = flag("--confirm-risk", in: &args)
        let shouldWait = flag("--wait", in: &args)
        guard args.count == 2, let x = Double(args[0]), let y = Double(args[1]) else {
            try fail("用法：xiaomi-harness tap X Y")
        }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        if !confirmRisk,
           let risky = riskyText(atX: x, y: y, in: try recognize(window)) {
            try fail("坐标靠近高风险按钮“\(risky.text)”。征得用户同意后添加 --confirm-risk。")
        }
        let baseline = try actionBaseline(shouldWait, window: window)
        try tap(window, x: x, y: y)
        if shouldWait { try json(settleAction("tap", window: window, timeout: 6, baseline: baseline)) }

    case "tap-text":
        let force = flag("--force", in: &args)
        let confirmRisk = flag("--confirm-risk", in: &args)
        let shouldWait = flag("--wait", in: &args)
        let exact = flag("--exact", in: &args)
        let index = Int(try option("--index", in: &args) ?? "0") ?? 0
        let query = args.joined(separator: " ")
        guard !query.isEmpty else { try fail("tap-text 缺少文字。") }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        let boxes = try recognize(window)
        let matches = matchingText(boxes, query: query, exact: exact)
        guard matches.indices.contains(index) else {
            try fail("找不到第 \(index) 个“\(query)”。当前可见：\(boxes.prefix(30).map(\.text).joined(separator: " | "))")
        }
        let match = matches[index]
        if isRisky(match.text), !confirmRisk {
            try fail("“\(match.text)”可能产生对外或难以撤销的操作。征得用户同意后添加 --confirm-risk。")
        }
        let baseline = try actionBaseline(shouldWait, window: window)
        try tap(window, x: match.x, y: match.y)
        try json(match)
        if shouldWait { try json(settleAction("tap-text", window: window, timeout: 6, baseline: baseline)) }

    case "long-press":
        let force = flag("--force", in: &args)
        let duration = Double(try option("--duration", in: &args) ?? "0.8") ?? 0.8
        guard args.count == 2, let x = Double(args[0]), let y = Double(args[1]) else {
            try fail("用法：xiaomi-harness long-press X Y")
        }
        guard duration >= 0.3, duration <= 10 else { try fail("duration 必须在 0.3 到 10 秒之间。") }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        try longPress(window, x: x, y: y, duration: duration)

    case "swipe":
        guard flag("--experimental", in: &args) else {
            try fail("小米互联可能把合成拖拽解释成点击；确认接受风险后添加 --experimental，列表滚动优先使用 scroll。")
        }
        let force = flag("--force", in: &args)
        let shouldWait = flag("--wait", in: &args)
        guard let direction = args.first else { try fail("swipe 缺少方向。") }
        args.removeFirst()
        let distance = Double(try option("--distance", in: &args) ?? "0.45") ?? 0.45
        guard distance > 0, distance <= 0.8 else { try fail("distance 必须在 0 到 0.8 之间。") }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        let vector: (Double, Double)
        switch direction {
        case "up": vector = (0, -1)
        case "down": vector = (0, 1)
        case "left": vector = (-1, 0)
        case "right": vector = (1, 0)
        default: try fail("方向必须是 up/down/left/right。")
        }
        let center = CGPoint(x: window.width / 2, y: window.height / 2)
        let offset = CGPoint(
            x: vector.0 * window.width * distance / 2,
            y: vector.1 * window.height * distance / 2
        )
        let start = CGPoint(x: center.x - offset.x, y: center.y - offset.y)
        let end = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
        let baseline = try actionBaseline(shouldWait, window: window)
        try drag(window, from: start, to: end)
        if shouldWait { try json(settleAction("swipe", window: window, timeout: 6, baseline: baseline)) }

    case "scroll":
        let force = flag("--force", in: &args)
        let shouldWait = flag("--wait", in: &args)
        let amount = Int(try option("--amount", in: &args) ?? "420") ?? 420
        guard let direction = args.first, ["up", "down"].contains(direction) else {
            try fail("scroll 方向必须是 up 或 down。")
        }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        let baseline = try actionBaseline(shouldWait, window: window)
        try scroll(window, amount: direction == "up" ? -abs(amount) : abs(amount))
        if shouldWait { try json(settleAction("scroll", window: window, timeout: 6, baseline: baseline)) }

    case "open-app":
        let force = flag("--force", in: &args)
        let shouldWait = flag("--wait", in: &args)
        let appName = args.joined(separator: " ")
        guard !appName.isEmpty else { try fail("open-app 缺少 App 名称。") }
        let window = try selectedWindow(requestedID)
        try navigate("home", window: window)
        _ = try waitStable(window, timeout: 4)
        try requireReady(window, force: force)
        let boxes = try recognize(try refreshed(window))
        let exact = matchingText(boxes, query: appName, exact: true)
        let matches = exact.isEmpty
            ? matchingText(boxes, query: appName, exact: false) : exact
        guard let match = matches.first else {
            try fail("桌面当前页找不到 App“\(appName)”。当前可见：\(boxes.map(\.text).joined(separator: " | "))")
        }
        let baseline = try actionBaseline(shouldWait, window: window)
        try tap(window, x: match.x, y: match.y)
        try json(match)
        if shouldWait { try json(settleAction("open-app", window: window, timeout: 8, baseline: baseline)) }

    case "type":
        let force = flag("--force", in: &args)
        let shouldWait = flag("--wait", in: &args)
        let syncDelay = Double(try option("--sync-delay", in: &args) ?? "3") ?? 3
        guard syncDelay >= 0, syncDelay <= 10 else { try fail("sync-delay 必须在 0 到 10 秒之间。") }
        guard !args.isEmpty else { try fail("type 缺少文字。") }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        let baseline = try actionBaseline(shouldWait, window: window)
        try typeText(args.joined(separator: " "), syncDelay: syncDelay)
        if shouldWait { try json(settleAction("type", window: window, timeout: 6, baseline: baseline)) }

    case "press":
        let force = flag("--force", in: &args)
        let confirmRisk = flag("--confirm-risk", in: &args)
        guard args.count == 1 else { try fail("press 缺少按键名。") }
        if ["return", "enter"].contains(args[0].lowercased()), !confirmRisk {
            try fail("Return 可能提交表单或发送内容。确认不会产生高风险动作，或征得用户同意后添加 --confirm-risk。")
        }
        let window = try selectedWindow(requestedID)
        try requireReady(window, force: force)
        try press(args[0], window: window)

    case "back", "home", "recents":
        let shouldWait = flag("--wait", in: &args)
        let window = try selectedWindow(requestedID)
        let baseline = try actionBaseline(shouldWait, window: window)
        try navigate(command, window: window)
        if shouldWait { try json(settleAction(command, window: window, timeout: 6, baseline: baseline)) }

    case "wait-stable":
        let timeout = Double(try option("--timeout", in: &args) ?? "6") ?? 6
        let changedThreshold = Double(
            try option("--changed-threshold", in: &args) ?? "0.02"
        ) ?? 0.02
        guard changedThreshold > 0, changedThreshold < 1 else {
            try fail("changed-threshold 必须在 0 到 1 之间。")
        }
        let result = try waitStable(
            try selectedWindow(requestedID), timeout: timeout,
            changedThreshold: changedThreshold
        )
        try json(StableResult(
            stable: result.0,
            seconds: (result.1 * 100).rounded() / 100,
            changedPixelRatio: (result.2 * 100_000).rounded() / 100_000
        ))

    case "self-test":
        try assertSelfTest()

    default:
        try fail("未知命令：\(command)\n\n\(usage)")
    }
}

do {
    try main()
} catch {
    FileHandle.standardError.write(Data("错误：\(error.localizedDescription)\n".utf8))
    exit(1)
}
