import AppKit
import CoreAudio
import CoreGraphics
import CoreMediaIO
import Foundation

// MARK: - Paths and configuration

enum Storage {
    static let directory: URL = {
        if let override = ProcessInfo.processInfo.environment["EXERCISE_BREAK_DATA_DIR"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ExerciseBreak", isDirectory: true)
    }()

    static var configURL: URL { directory.appendingPathComponent("config.json") }
    static var stateURL: URL { directory.appendingPathComponent("state.json") }

    static func ensureDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}

struct BreakConfig: Codable {
    var intervalMinutes: Double = 30
    var durationSeconds: Int = 120
    var postponeSeconds: Int = 300
    var checkIntervalSeconds: Double = 15
    var skipWhenMicrophoneActive: Bool = true
    var skipWeChatVoiceCall: Bool = true
    var skipWhenCameraActive: Bool = true
    var skipWhenLiveOrRecordingAppRunning: Bool = true
    var skipIfMeetingAppRunning: Bool = false
    var additionalBusyApps: [String] = []
    var exerciseSuggestions: [String] = [
        "蛙跳 15–20 次",
        "俯卧撑 8–15 个",
        "徒手深蹲 15–20 次",
        "开合跳 30 秒",
        "高抬腿 30 秒",
        "弓步左右各 10 次",
        "平板支撑 30–45 秒",
        "肩颈拉伸与原地快走",
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        intervalMinutes = try c.decodeIfPresent(Double.self, forKey: .intervalMinutes) ?? 30
        durationSeconds = try c.decodeIfPresent(Int.self, forKey: .durationSeconds) ?? 120
        postponeSeconds = try c.decodeIfPresent(Int.self, forKey: .postponeSeconds) ?? 300
        checkIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .checkIntervalSeconds) ?? 15
        skipWhenMicrophoneActive = try c.decodeIfPresent(Bool.self, forKey: .skipWhenMicrophoneActive) ?? true
        skipWeChatVoiceCall = try c.decodeIfPresent(Bool.self, forKey: .skipWeChatVoiceCall) ?? true
        skipWhenCameraActive = try c.decodeIfPresent(Bool.self, forKey: .skipWhenCameraActive) ?? true
        skipWhenLiveOrRecordingAppRunning = try c.decodeIfPresent(Bool.self, forKey: .skipWhenLiveOrRecordingAppRunning) ?? true
        skipIfMeetingAppRunning = try c.decodeIfPresent(Bool.self, forKey: .skipIfMeetingAppRunning) ?? false
        additionalBusyApps = try c.decodeIfPresent([String].self, forKey: .additionalBusyApps) ?? []
        exerciseSuggestions = try c.decodeIfPresent([String].self, forKey: .exerciseSuggestions) ?? BreakConfig().exerciseSuggestions
    }

    static func load() -> BreakConfig {
        Storage.ensureDirectory()
        guard let data = try? Data(contentsOf: Storage.configURL),
              let config = try? JSONDecoder().decode(BreakConfig.self, from: data) else {
            return BreakConfig()
        }
        return config
    }

    func normalized() -> BreakConfig {
        var result = self
        result.intervalMinutes = min(max(result.intervalMinutes, 0.05), 24 * 60)
        result.durationSeconds = min(max(result.durationSeconds, 3), 3600)
        result.postponeSeconds = min(max(result.postponeSeconds, 15), 24 * 3600)
        result.checkIntervalSeconds = min(max(result.checkIntervalSeconds, 2), 300)
        if result.exerciseSuggestions.isEmpty {
            result.exerciseSuggestions = BreakConfig().exerciseSuggestions
        }
        return result
    }
}

struct SchedulerState: Codable {
    var nextBreakAt: Date?
    var lastCompletedAt: Date?
    var lastInterruptedAt: Date?
    var status: String = "starting"
    var detail: String?
    var updatedAt: Date = Date()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nextBreakAt = try c.decodeIfPresent(Date.self, forKey: .nextBreakAt)
        lastCompletedAt = try c.decodeIfPresent(Date.self, forKey: .lastCompletedAt)
        lastInterruptedAt = try c.decodeIfPresent(Date.self, forKey: .lastInterruptedAt)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "starting"
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

final class StateStore {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func load() -> SchedulerState {
        Storage.ensureDirectory()
        guard let data = try? Data(contentsOf: Storage.stateURL),
              let state = try? decoder.decode(SchedulerState.self, from: data) else {
            return SchedulerState()
        }
        return state
    }

    func save(_ state: SchedulerState) {
        Storage.ensureDirectory()
        var value = state
        value.updatedAt = Date()
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: Storage.stateURL, options: .atomic)
    }
}

// MARK: - Meeting activity detection

struct AudioActivity {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let input: Bool
    let output: Bool

    var dictionary: [String: Any] {
        [
            "pid": Int(pid),
            "name": name,
            "bundle_id": bundleID ?? NSNull(),
            "input": input,
            "output": output,
        ]
    }
}

struct MeetingCheck {
    let meeting: Bool
    let kind: String?
    let reason: String?
    let activities: [AudioActivity]
    var cameraDevicesInUse: Int = 0
    var busyApps: [String] = []

    var dictionary: [String: Any] {
        [
            "meeting": meeting,
            "kind": kind ?? NSNull(),
            "reason": reason ?? NSNull(),
            "active_audio": activities.map(\.dictionary),
            "camera_devices_in_use": cameraDevicesInUse,
            "busy_apps": busyApps,
        ]
    }
}

enum AudioDetectorError: LocalizedError {
    case propertySizeFailed(OSStatus)
    case processListFailed(OSStatus)
    case cameraListSizeFailed(OSStatus)
    case cameraListFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .propertySizeFailed(let status):
            return "无法读取 CoreAudio 进程列表大小（\(status)）"
        case .processListFailed(let status):
            return "无法读取 CoreAudio 进程列表（\(status)）"
        case .cameraListSizeFailed(let status):
            return "无法读取摄像头列表大小（\(status)）"
        case .cameraListFailed(let status):
            return "无法读取摄像头列表（\(status)）"
        }
    }
}

enum MeetingDetector {
    private static let knownBundleFragments = [
        "zoom", "tencentmeeting", "wemeet", "microsoft.teams", "teams.",
        "lark", "feishu", "dingtalk", "webex", "facetime", "slack",
        "discord", "wework", "welink", "bluejeans", "gotomeeting",
    ]

    private static let knownNameFragments = [
        "zoom", "腾讯会议", "wemeet", "microsoft teams", "teams", "飞书",
        "lark", "feishu", "钉钉", "dingtalk", "webex", "facetime",
        "slack", "discord", "企业微信", "welink", "bluejeans", "gotomeeting",
    ]

    // WeChat is deliberately absent from meeting-speaker detection: playing a
    // voice message is not a call. Its active microphone stream is handled separately.
    private static let weChatBundleFragments = [
        "com.tencent.xinwechat", "com.tencent.wechat", "com.tencent.weixin",
    ]
    private static let weChatNames: Set<String> = ["wechat", "微信", "weixin"]

    // macOS has no public API for identifying which process is recording the
    // screen. These are conservative "app running means busy" matches for tools
    // whose open window commonly means a live stream or recording is in progress.
    private static let liveOrRecordingBundleFragments = [
        "com.obsproject.obs-studio", "screenstudio", "com.apple.quicktimeplayer",
        "douyin.webcast", "douyinwecast", "xhs.live", "xiaohongshu.live",
        "bilibili.live", "livehime", "screenflow", "camtasia", "techsmith",
        "cleanshot", "getcleanshot", "com.loom.", "com.wambo.kap", "screenpal", "xsplit",
        "streamlabs", "ecamm", "vmix", "manycam", "screenrec", "bandicam",
    ]
    private static let liveOrRecordingNameFragments = [
        "obs studio", "streamlabs", "screen studio", "quicktime player",
        "抖音直播伴侣", "直播伴侣", "小红书直播助手", "哔哩哔哩直播姬", "bilibili live",
        "screenflow", "camtasia", "cleanshot", "screenpal", "xsplit",
        "ecamm live", "manycam", "screenrec", "bandicam", "录屏", "直播姬",
    ]
    private static let liveOrRecordingExactNames: Set<String> = ["obs", "loom", "kap"]

    private static func scalar<T: FixedWidthInteger>(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        as type: T.Type
    ) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = T()
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, pointer)
        }
        return status == noErr ? value : nil
    }

    static func activeAudio() throws -> [AudioActivity] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size)
        guard status == noErr else { throw AudioDetectorError.propertySizeFailed(status) }

        let count = Int(size) / MemoryLayout<AudioObjectID>.stride
        guard count > 0 else { return [] }
        var objectIDs = [AudioObjectID](repeating: 0, count: count)
        status = AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &objectIDs)
        guard status == noErr else { throw AudioDetectorError.processListFailed(status) }

        return objectIDs.compactMap { objectID in
            guard let pidValue = scalar(objectID, selector: kAudioProcessPropertyPID, as: Int32.self) else {
                return nil
            }
            let input = scalar(objectID, selector: kAudioProcessPropertyIsRunningInput, as: UInt32.self) == 1
            let output = scalar(objectID, selector: kAudioProcessPropertyIsRunningOutput, as: UInt32.self) == 1
            guard input || output else { return nil }

            let pid = pid_t(pidValue)
            let app = NSRunningApplication(processIdentifier: pid)
            let name = app?.localizedName ?? "进程 \(pid)"
            let bundleID = app?.bundleIdentifier
            return AudioActivity(pid: pid, name: name, bundleID: bundleID, input: input, output: output)
        }
    }

    private static func cmioScalar<T: FixedWidthInteger>(
        _ objectID: CMIOObjectID,
        selector: CMIOObjectPropertySelector,
        as type: T.Type
    ) -> T? {
        var address = CMIOObjectPropertyAddress(
            mSelector: selector,
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var value = T()
        let size = UInt32(MemoryLayout<T>.size)
        var dataUsed: UInt32 = 0
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            CMIOObjectGetPropertyData(objectID, &address, 0, nil, size, &dataUsed, pointer)
        }
        return status == noErr ? value : nil
    }

    static func cameraDevicesInUse() throws -> Int {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        let systemObject = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        var status = CMIOObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size)
        guard status == noErr else { throw AudioDetectorError.cameraListSizeFailed(status) }

        let count = Int(size) / MemoryLayout<CMIOObjectID>.stride
        guard count > 0 else { return 0 }
        var deviceIDs = [CMIOObjectID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0
        status = CMIOObjectGetPropertyData(systemObject, &address, 0, nil, size, &dataUsed, &deviceIDs)
        guard status == noErr else { throw AudioDetectorError.cameraListFailed(status) }

        return deviceIDs.reduce(0) { total, deviceID in
            let running = cmioScalar(
                deviceID,
                selector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                as: UInt32.self
            ) == 1
            return total + (running ? 1 : 0)
        }
    }

    private static func matches(name: String, bundleID: String?, fragments: [String]) -> Bool {
        let lowerName = name.lowercased()
        let lowerBundle = (bundleID ?? "").lowercased()
        return fragments.contains { fragment in
            lowerName.contains(fragment.lowercased()) || lowerBundle.contains(fragment.lowercased())
        }
    }

    private static func isWeChat(name: String, bundleID: String?) -> Bool {
        let lowerName = name.lowercased()
        if weChatNames.contains(lowerName) { return true }
        return weChatBundleFragments.contains { (bundleID ?? "").lowercased().contains($0) }
    }

    private static func liveOrRecordingApps(config: BreakConfig) -> [String] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let name = app.localizedName, !name.isEmpty else { return nil }
            let builtIn = liveOrRecordingExactNames.contains(name.lowercased()) || matches(
                name: name,
                bundleID: app.bundleIdentifier,
                fragments: liveOrRecordingNameFragments + liveOrRecordingBundleFragments
            )
            let additional = matches(
                name: name,
                bundleID: app.bundleIdentifier,
                fragments: config.additionalBusyApps
            )
            return builtIn || additional ? name : nil
        }
    }

    private static func isMeetingApp(name: String, bundleID: String?) -> Bool {
        let lowerName = name.lowercased()
        let lowerBundle = (bundleID ?? "").lowercased()
        if knownNameFragments.contains(where: { lowerName.contains($0) }) { return true }
        return knownBundleFragments.contains(where: { lowerBundle.contains($0) })
    }

    static func check(config: BreakConfig) throws -> MeetingCheck {
        let activities = try activeAudio()
        let microphoneUsers = activities.filter(\.input)

        if config.skipWeChatVoiceCall {
            let weChatUsers = microphoneUsers.filter {
                isWeChat(name: $0.name, bundleID: $0.bundleID)
            }
            if !weChatUsers.isEmpty {
                return MeetingCheck(
                    meeting: true,
                    kind: "wechat-voice",
                    reason: "微信正在使用麦克风（语音或视频通话）",
                    activities: activities
                )
            }
        }

        if config.skipWhenMicrophoneActive, !microphoneUsers.isEmpty {
            let names = microphoneUsers.map(\.name).joined(separator: "、")
            return MeetingCheck(
                meeting: true,
                kind: "microphone",
                reason: "麦克风正在使用：\(names)",
                activities: activities
            )
        }

        let camerasInUse = config.skipWhenCameraActive ? try cameraDevicesInUse() : 0
        if camerasInUse > 0 {
            return MeetingCheck(
                meeting: true,
                kind: "camera",
                reason: "摄像头正在使用（\(camerasInUse) 个设备），可能正在直播、录制或视频通话",
                activities: activities,
                cameraDevicesInUse: camerasInUse
            )
        }

        if config.skipWhenLiveOrRecordingAppRunning {
            let apps = liveOrRecordingApps(config: config)
            if !apps.isEmpty {
                let names = Set(apps).sorted().joined(separator: "、")
                return MeetingCheck(
                    meeting: true,
                    kind: "live-or-recording-app",
                    reason: "直播或录屏软件正在运行：\(names)",
                    activities: activities,
                    busyApps: apps
                )
            }
        }

        let meetingSpeakers = activities.filter { activity in
            activity.output && isMeetingApp(name: activity.name, bundleID: activity.bundleID)
        }
        if !meetingSpeakers.isEmpty {
            let names = meetingSpeakers.map(\.name).joined(separator: "、")
            return MeetingCheck(
                meeting: true,
                kind: "meeting-audio",
                reason: "会议软件正在播放声音：\(names)",
                activities: activities
            )
        }

        if config.skipIfMeetingAppRunning {
            let running = NSWorkspace.shared.runningApplications.filter { app in
                guard let name = app.localizedName else { return false }
                return isMeetingApp(name: name, bundleID: app.bundleIdentifier)
            }
            if !running.isEmpty {
                let names = running.compactMap(\.localizedName).joined(separator: "、")
                return MeetingCheck(
                    meeting: true,
                    kind: "meeting-app-running",
                    reason: "会议软件正在运行：\(names)",
                    activities: activities
                )
            }
        }

        return MeetingCheck(
            meeting: false,
            kind: nil,
            reason: nil,
            activities: activities,
            cameraDevicesInUse: camerasInUse
        )
    }
}

func sessionBlockReason() -> String? {
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
        if let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool, !onConsole {
            return "当前不是本地图形会话"
        }
        if let locked = session["CGSSessionScreenIsLocked"] as? Bool, locked {
            return "屏幕已锁定"
        }
    }
    if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
        return "显示器处于休眠状态"
    }
    return nil
}

// MARK: - Full-screen exercise break

final class GradientBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0.055, green: 0.086, blue: 0.145, alpha: 1),
            NSColor(calibratedRed: 0.075, green: 0.19, blue: 0.25, alpha: 1),
            NSColor(calibratedRed: 0.09, green: 0.25, blue: 0.22, alpha: 1),
        ])
        gradient?.draw(in: bounds, angle: 90)

        let glow = NSColor(calibratedRed: 0.2, green: 0.85, blue: 0.65, alpha: 0.08)
        glow.setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 420, y: bounds.minY - 160, width: 620, height: 620)).fill()
    }
}

final class BreakWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class BreakViewController: NSViewController {
    private let duration: TimeInterval
    private let deadline: Date
    private let suggestions: [String]
    private let preview: Bool
    private let detectorConfig: BreakConfig
    private var timer: Timer?
    private var meetingTimer: Timer?
    private var finished = false
    private let timeLabel = NSTextField(labelWithString: "02:00")
    private let progress = NSProgressIndicator()

    init(duration: Int, suggestions: [String], preview: Bool, detectorConfig: BreakConfig) {
        self.duration = TimeInterval(duration)
        self.deadline = Date().addingTimeInterval(TimeInterval(duration))
        self.suggestions = Array(suggestions.shuffled().prefix(3))
        self.preview = preview
        self.detectorConfig = detectorConfig
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = GradientBackgroundView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "figure.run", accessibilityDescription: "锻炼")
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 42, weight: .medium)
        icon.contentTintColor = NSColor(calibratedRed: 0.45, green: 0.95, blue: 0.76, alpha: 1)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let eyebrow = makeLabel(
            preview ? "EXERCISE BREAK · 预览" : "EXERCISE BREAK · 活动时间",
            size: 13,
            weight: .semibold,
            color: NSColor(calibratedWhite: 0.72, alpha: 1)
        )
        let title = makeLabel("离开椅子，动两分钟", size: 34, weight: .bold, color: .white)
        let subtitle = makeLabel("不用追求强度，舒展身体、让血液循环起来就好", size: 16, weight: .regular,
                                 color: NSColor(calibratedWhite: 0.82, alpha: 1))

        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 64, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.alignment = .center
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = duration
        progress.doubleValue = duration
        progress.isIndeterminate = false
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.widthAnchor.constraint(equalToConstant: 430).isActive = true
        progress.heightAnchor.constraint(equalToConstant: 8).isActive = true

        let exerciseStack = NSStackView()
        exerciseStack.orientation = .vertical
        exerciseStack.alignment = .centerX
        exerciseStack.spacing = 8
        for suggestion in suggestions {
            let label = makeLabel(suggestion, size: 19, weight: .medium, color: .white)
            exerciseStack.addArrangedSubview(label)
        }

        let footer = makeLabel(
            "倒计时结束自动恢复 · 如果会议开始，会自动让位\n紧急管理：在终端运行 python3 ~/.agents/skills/exercise-break/scripts/manage.py pause",
            size: 12,
            weight: .regular,
            color: NSColor(calibratedWhite: 0.68, alpha: 1)
        )
        footer.alignment = .center
        footer.maximumNumberOfLines = 2

        let stack = NSStackView(views: [icon, eyebrow, title, subtitle, timeLabel, progress, exerciseStack, footer])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.setCustomSpacing(24, after: subtitle)
        stack.setCustomSpacing(20, after: progress)
        stack.setCustomSpacing(26, after: exerciseStack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 48),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -48),
            stack.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: 36),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -36),
        ])

        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer!, forMode: .common)

        meetingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkForMeeting()
        }
        RunLoop.main.add(meetingTimer!, forMode: .common)
        tick()
    }

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func tick() {
        let remaining = max(0, deadline.timeIntervalSinceNow)
        let total = Int(ceil(remaining))
        timeLabel.stringValue = String(format: "%02d:%02d", total / 60, total % 60)
        progress.doubleValue = remaining
        if remaining <= 0 { finish(status: 0) }
    }

    private func checkForMeeting() {
        guard let check = try? MeetingDetector.check(config: detectorConfig), check.meeting else { return }
        finish(status: 2)
    }

    private func finish(status: Int32) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        meetingTimer?.invalidate()
        exit(status)
    }
}

final class BreakAppDelegate: NSObject, NSApplicationDelegate {
    private let duration: Int
    private let suggestions: [String]
    private let preview: Bool
    private let config: BreakConfig
    private var controllers: [BreakViewController] = []
    private var keyMonitor: Any?

    init(duration: Int, suggestions: [String], preview: Bool, config: BreakConfig) {
        self.duration = duration
        self.suggestions = suggestions
        self.preview = preview
        self.config = config
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        createWindows()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenConfigurationChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keys = ["q", "w", "m", "h"]
            if event.modifierFlags.contains(.command),
               let characters = event.charactersIgnoringModifiers?.lowercased(),
               keys.contains(characters) {
                return nil
            }
            if event.keyCode == 53 { return nil } // Escape
            return event
        }
    }

    @objc private func screenConfigurationChanged() {
        createWindows()
    }

    private func createWindows() {
        for screen in NSScreen.screens {
            let controller = BreakViewController(
                duration: duration,
                suggestions: suggestions,
                preview: preview,
                detectorConfig: config
            )
            let window = BreakWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.contentViewController = controller
            window.setFrame(screen.frame, display: true)
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.backgroundColor = .black
            window.makeKeyAndOrderFront(nil)
            controllers.append(controller)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

func runBreak(duration: Int?, preview: Bool, config: BreakConfig) -> Never {
    let app = NSApplication.shared
    let actualDuration = duration ?? config.durationSeconds
    let delegate = BreakAppDelegate(
        duration: actualDuration,
        suggestions: config.exerciseSuggestions,
        preview: preview,
        config: config
    )
    app.delegate = delegate
    app.run()
    exit(0)
}

func renderSnapshot(outputPath: String, config: BreakConfig) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = BreakViewController(
        duration: config.durationSeconds,
        suggestions: config.exerciseSuggestions,
        preview: true,
        detectorConfig: config
    )
    let view = controller.view
    view.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
    view.updateConstraintsForSubtreeIfNeeded()
    view.layoutSubtreeIfNeeded()

    guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        fputs("无法创建界面图像\n", stderr)
        exit(1)
    }
    view.cacheDisplay(in: view.bounds, to: representation)
    guard let data = representation.representation(using: .png, properties: [:]) else {
        fputs("无法编码 PNG\n", stderr)
        exit(1)
    }
    do {
        try data.write(to: URL(fileURLWithPath: outputPath))
        print(outputPath)
        exit(0)
    } catch {
        fputs("无法写入截图：\(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

// MARK: - Scheduler

final class Scheduler {
    private let config: BreakConfig
    private let store = StateStore()
    private var state: SchedulerState
    private var timer: Timer?
    private var breakProcess: Process?
    private var lastLoggedStatus = ""

    init(config: BreakConfig) {
        self.config = config
        state = store.load()
        if state.nextBreakAt == nil {
            state.nextBreakAt = Date().addingTimeInterval(config.intervalMinutes * 60)
        }
        if state.status.isEmpty { state.status = "waiting" }
        store.save(state)
    }

    func start() {
        log("调度器已启动：间隔 \(config.intervalMinutes) 分钟，锻炼 \(config.durationSeconds) 秒")
        let timer = Timer.scheduledTimer(
            withTimeInterval: config.checkIntervalSeconds,
            repeats: true
        ) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = min(5, config.checkIntervalSeconds / 3)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        RunLoop.main.run()
    }

    private func log(_ message: String) {
        let formatter = ISO8601DateFormatter()
        fputs("[\(formatter.string(from: Date()))] \(message)\n", stderr)
    }

    private func update(status: String, detail: String? = nil) {
        state.status = status
        state.detail = detail
        store.save(state)
        let signature = "\(status)|\(detail ?? "")"
        if signature != lastLoggedStatus {
            log(detail.map { "\(status): \($0)" } ?? status)
            lastLoggedStatus = signature
        }
    }

    private func postpone(seconds: Int, status: String, detail: String) {
        state.nextBreakAt = Date().addingTimeInterval(TimeInterval(seconds))
        update(status: status, detail: detail)
    }

    private func tick() {
        guard breakProcess == nil else { return }
        let now = Date()
        if let next = state.nextBreakAt, now < next { return }

        if let reason = sessionBlockReason() {
            postpone(seconds: 60, status: "display-unavailable", detail: reason)
            return
        }

        do {
            let meeting = try MeetingDetector.check(config: config)
            if meeting.meeting {
                postpone(
                    seconds: config.postponeSeconds,
                    status: "meeting-postponed",
                    detail: meeting.reason ?? "检测到会议或麦克风活动"
                )
                return
            }
        } catch {
            // If activity cannot be determined, fail safe and do not cover the screen.
            postpone(
                seconds: 60,
                status: "meeting-check-unavailable",
                detail: error.localizedDescription
            )
            return
        }

        startBreak()
    }

    private func startBreak() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["break", "--seconds", String(config.durationSeconds)]
        breakProcess = process

        // If the scheduler is killed while the child is running, do not immediately retry.
        state.nextBreakAt = Date().addingTimeInterval(TimeInterval(config.postponeSeconds + config.durationSeconds))
        update(status: "break-active", detail: "全屏锻炼倒计时进行中")

        process.terminationHandler = { [weak self] finishedProcess in
            DispatchQueue.main.async {
                self?.breakFinished(status: finishedProcess.terminationStatus)
            }
        }

        do {
            try process.run()
        } catch {
            breakProcess = nil
            postpone(seconds: 60, status: "break-launch-failed", detail: error.localizedDescription)
        }
    }

    private func breakFinished(status: Int32) {
        breakProcess = nil
        let now = Date()

        switch status {
        case 0:
            state.lastCompletedAt = now
            state.nextBreakAt = now.addingTimeInterval(config.intervalMinutes * 60)
            update(status: "waiting", detail: "本次锻炼已完成")
        case 2:
            state.lastInterruptedAt = now
            postpone(seconds: config.postponeSeconds, status: "meeting-postponed",
                     detail: "会议或麦克风活动开始，本次提醒已自动让位")
        default:
            state.lastInterruptedAt = now
            postpone(seconds: config.postponeSeconds, status: "interrupted",
                     detail: "倒计时被提前结束；已顺延，不会立即反复锁屏")
        }
    }

    func terminateActiveBreak() {
        breakProcess?.terminate()
    }
}

func runScheduler(config: BreakConfig) -> Never {
    let scheduler = Scheduler(config: config)
    var schedulerReference: Scheduler? = scheduler

    var signalSources: [DispatchSourceSignal] = []
    for signalValue in [SIGTERM, SIGINT] {
        signal(signalValue, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalValue, queue: .main)
        source.setEventHandler {
            schedulerReference?.terminateActiveBreak()
            exit(0)
        }
        source.resume()
        signalSources.append(source)
    }

    withExtendedLifetime(signalSources) {
        scheduler.start()
    }
    schedulerReference = nil
    exit(0)
}

// MARK: - CLI

func optionValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func printUsage() -> Never {
    print("""
    用法:
      exercise-break run
      exercise-break break [--seconds 120] [--preview]
      exercise-break meeting
      exercise-break snapshot --output /tmp/exercise.png

    环境变量:
      EXERCISE_BREAK_DATA_DIR  覆盖配置和状态目录（用于测试）
    """)
    exit(64)
}

Storage.ensureDirectory()
let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "run"
let config = BreakConfig.load().normalized()

switch command {
case "run":
    runScheduler(config: config)
case "break":
    let seconds = optionValue("--seconds", in: arguments).flatMap(Int.init)
    let preview = arguments.contains("--preview")
    runBreak(duration: seconds, preview: preview, config: config)
case "snapshot":
    guard let output = optionValue("--output", in: arguments) else {
        fputs("snapshot 需要 --output <path>\n", stderr)
        exit(64)
    }
    renderSnapshot(outputPath: output, config: config)
case "meeting":
    do {
        let result = try MeetingDetector.check(config: config)
        let data = try JSONSerialization.data(withJSONObject: result.dictionary, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        exit(result.meeting ? 10 : 0)
    } catch {
        fputs("会议检测失败：\(error.localizedDescription)\n", stderr)
        exit(1)
    }
default:
    printUsage()
}
