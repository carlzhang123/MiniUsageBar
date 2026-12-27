// MiniUsageBar — Mini 用量条
// Copyright (c) 2026 carlzhang (Carl Zhang)
// SPDX-License-Identifier: AGPL-3.0-only
// Author: carlzhang (https://github.com/carlzhang123)
// Source: https://github.com/carlzhang123/MiniUsageBar
// See LICENSE in the repository root for the full license terms.

import AppKit
import Foundation

struct UsageWindow {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date?

    var remainingPercent: Double {
        100 - usedPercent
    }
}

struct UsageSnapshot {
    let fiveHour: UsageWindow?
    let weekly: UsageWindow?
    let fetchedAt: Date
}

struct AntigravityUsageSnapshot {
    let gemini: UsageSnapshot?
    /// Claude and GPT models group inside Antigravity (fetched and retained, not displayed yet).
    let thirdParty: UsageSnapshot?
    let fetchedAt: Date
}

enum UsageError: LocalizedError {
    case codexNotFound
    case timedOut
    case processFailed(String)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .codexNotFound:
            return "找不到 Codex 命令行组件"
        case .timedOut:
            return "读取用量超时"
        case .processFailed(let message):
            return message.isEmpty ? "Codex 剩余用量读取失败" : message
        case .malformedResponse:
            return "Codex 返回了无法识别的用量数据"
        }
    }
}

enum AntigravityUsageError: LocalizedError {
    case cliNotFound
    case timedOut
    case processFailed(String)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "找不到 Antigravity 命令行组件 (agy)"
        case .timedOut:
            return "读取 Antigravity 用量超时"
        case .processFailed(let message):
            return message.isEmpty ? "Antigravity 剩余用量读取失败" : message
        case .malformedResponse:
            return "Antigravity 返回了无法识别的用量数据"
        }
    }
}

final class UsageService {
    private let queue = DispatchQueue(label: "mini-usage.fetch", qos: .utility)

    func fetch(completion: @escaping (Result<UsageSnapshot, Error>) -> Void) {
        queue.async {
            let result = Result { try self.fetchSynchronously() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func codexURL() throws -> URL {
        let fileManager = FileManager.default
        var candidates: [String] = []

        if let bundled = Bundle.main.path(forResource: "codex", ofType: nil) {
            candidates.append(bundled)
        }

        var applicationURLs: [URL] = []
        for bundleIdentifier in ["com.openai.codex", "com.openai.chatgpt", "com.openai.chat"] {
            if let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                applicationURLs.append(applicationURL)
            }
        }

        let applicationFolders = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        for folder in applicationFolders {
            guard let contents = try? fileManager.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            applicationURLs.append(contentsOf: contents.filter {
                let name = $0.deletingPathExtension().lastPathComponent.lowercased()
                return $0.pathExtension == "app" && (name.contains("chatgpt") || name.contains("codex"))
            })
        }

        let relativeCodexPaths = [
            "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "Contents/Resources/codex-cli/bin/codex",
            "Contents/Resources/codex-cli/codex",
            "Contents/Resources/codex",
            "Contents/MacOS/codex"
        ]
        for applicationURL in applicationURLs {
            for relativePath in relativeCodexPaths {
                candidates.append(applicationURL.appendingPathComponent(relativePath).path)
            }
        }

        candidates.append(contentsOf: [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path,
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".bun/bin/codex").path
        ])

        if let path = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        throw UsageError.codexNotFound
    }

    private func fetchSynchronously() throws -> UsageSnapshot {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var lineBuffer = Data()
        var response: [String: Any]?

        process.executableURL = try codexURL()
        process.arguments = ["app-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            lock.lock()
            lineBuffer.append(chunk)
            while let newline = lineBuffer.firstIndex(of: 0x0A) {
                let line = lineBuffer.prefix(upTo: newline)
                lineBuffer.removeSubrange(...newline)
                if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                   (object["id"] as? Int) == 1 {
                    response = object
                    semaphore.signal()
                    break
                }
            }
            lock.unlock()
        }

        try process.run()
        let requests = [
            ["method": "initialize", "id": 0, "params": ["clientInfo": ["name": "mini_usage_overlay", "title": "Mini Usage Overlay", "version": "0.1.0"]]],
            ["method": "initialized", "params": [:]],
            ["method": "account/rateLimits/read", "id": 1]
        ] as [[String: Any]]

        for request in requests {
            var data = try JSONSerialization.data(withJSONObject: request)
            data.append(0x0A)
            input.fileHandleForWriting.write(data)
        }

        let waitResult = semaphore.wait(timeout: .now() + 15)
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }

        guard waitResult == .success else { throw UsageError.timedOut }
        guard let response else { throw UsageError.malformedResponse }
        if let error = response["error"] as? [String: Any] {
            throw UsageError.processFailed(error["message"] as? String ?? "Codex 剩余用量读取失败")
        }
        guard let result = response["result"] as? [String: Any] else {
            throw UsageError.malformedResponse
        }

        return try parseSnapshot(result: result)
    }

    func parseSnapshot(result: [String: Any]) throws -> UsageSnapshot {
        let bucket: [String: Any]?
        if let buckets = result["rateLimitsByLimitId"] as? [String: Any] {
            bucket = (buckets["codex"] as? [String: Any]) ?? (result["rateLimits"] as? [String: Any])
        } else {
            bucket = result["rateLimits"] as? [String: Any]
        }

        guard let bucket else { throw UsageError.malformedResponse }
        // Slot names do not identify the period: weekly-only accounts use primary.
        let windows = [parseWindow(bucket["primary"]), parseWindow(bucket["secondary"])].compactMap { $0 }
        let fiveHour = windows.first { $0.windowMinutes == 300 }
        let weekly = windows.first { $0.windowMinutes == 10080 }
        guard fiveHour != nil || weekly != nil else { throw UsageError.malformedResponse }
        return UsageSnapshot(fiveHour: fiveHour, weekly: weekly, fetchedAt: Date())
    }

    private func parseWindow(_ value: Any?) -> UsageWindow? {
        guard let object = value as? [String: Any],
              let used = (object["usedPercent"] as? NSNumber)?.doubleValue,
              let minutes = (object["windowDurationMins"] as? NSNumber)?.intValue else { return nil }
        let resetSeconds = (object["resetsAt"] as? NSNumber)?.doubleValue
        return UsageWindow(
            usedPercent: max(0, min(100, used)),
            windowMinutes: minutes,
            resetsAt: resetSeconds.map(Date.init(timeIntervalSince1970:))
        )
    }
}

final class AntigravityUsageService {
    private let queue = DispatchQueue(label: "mini-usage.antigravity.fetch", qos: .utility)

    func fetch(completion: @escaping (Result<AntigravityUsageSnapshot, Error>) -> Void) {
        queue.async {
            let result = Result { try self.fetchSynchronously() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func agyURL() throws -> URL {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        var candidates: [String] = []

        if let bundled = Bundle.main.path(forResource: "agy", ofType: nil) {
            candidates.append(bundled)
        }

        candidates.append(contentsOf: [
            home.appendingPathComponent(".gemini/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home.appendingPathComponent(".local/bin/agy").path
        ])

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("agy").path)
            }
        }

        if let path = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        throw AntigravityUsageError.cliNotFound
    }

    private func fetchSynchronously() throws -> AntigravityUsageSnapshot {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var stdoutData = Data()
        var stderrData = Data()

        process.executableURL = try agyURL()
        process.arguments = ["usage", "--json"]
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            lock.lock()
            stdoutData.append(chunk)
            lock.unlock()
        }

        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            lock.lock()
            stderrData.append(chunk)
            lock.unlock()
        }

        process.terminationHandler = { _ in
            semaphore.signal()
        }

        try process.run()

        let waitResult = semaphore.wait(timeout: .now() + 20)
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil

        if waitResult != .success {
            if process.isRunning { process.terminate() }
            throw AntigravityUsageError.timedOut
        }

        let remainingOut = output.fileHandleForReading.readDataToEndOfFile()
        let remainingErr = errors.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        stdoutData.append(remainingOut)
        stderrData.append(remainingErr)
        let finalOut = stdoutData
        let finalErr = stderrData
        lock.unlock()

        if let snapshot = try? parseSnapshot(data: finalOut) {
            return snapshot
        }

        if process.terminationStatus != 0 {
            let errText = String(data: finalErr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let outText = String(data: finalOut, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let message = !errText.isEmpty ? errText : outText
            throw AntigravityUsageError.processFailed(message)
        }

        return try parseSnapshot(data: finalOut)
    }

    func parseSnapshot(data: Data) throws -> AntigravityUsageSnapshot {
        let jsonObject = try extractJSONObject(from: data)

        if let status = jsonObject["status"] as? String, status.uppercased() != "SUCCESS" {
            let message = (jsonObject["error"] as? String)
                ?? (jsonObject["response"] as? String)
                ?? "Antigravity 剩余用量读取失败"
            throw AntigravityUsageError.processFailed(message)
        }

        guard let command = jsonObject["command"] as? [String: Any],
              let commandData = command["data"] as? [String: Any],
              let groups = commandData["groups"] as? [[String: Any]] else {
            throw AntigravityUsageError.malformedResponse
        }

        let now = Date()
        var geminiSnapshot: UsageSnapshot?
        var thirdPartySnapshot: UsageSnapshot?

        for group in groups {
            let groupName = (group["name"] as? String ?? "").lowercased()
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            let bucketIDs = buckets.compactMap { ($0["id"] as? String)?.lowercased() }

            guard let snapshot = parseGroupSnapshot(buckets: buckets, fetchedAt: now) else { continue }

            if groupName.contains("gemini") || bucketIDs.contains(where: { $0.hasPrefix("gemini") }) {
                geminiSnapshot = snapshot
            } else if groupName.contains("claude") || groupName.contains("gpt") || bucketIDs.contains(where: { $0.hasPrefix("3p") }) {
                thirdPartySnapshot = snapshot
            }
        }

        guard geminiSnapshot != nil || thirdPartySnapshot != nil else {
            throw AntigravityUsageError.malformedResponse
        }

        return AntigravityUsageSnapshot(
            gemini: geminiSnapshot,
            thirdParty: thirdPartySnapshot,
            fetchedAt: now
        )
    }

    private func extractJSONObject(from data: Data) throws -> [String: Any] {
        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return direct
        }
        guard let rawText = String(data: data, encoding: .utf8) else {
            throw AntigravityUsageError.malformedResponse
        }
        // Fallback: find the JSON line if any leading/trailing text exists.
        for line in rawText.split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{"),
               let lineData = trimmed.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                return object
            }
        }
        throw AntigravityUsageError.malformedResponse
    }

    private func parseGroupSnapshot(buckets: [[String: Any]], fetchedAt: Date) -> UsageSnapshot? {
        var fiveHour: UsageWindow?
        var weekly: UsageWindow?

        for bucket in buckets {
            guard let remainingFraction = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
            let clampedRemaining = max(0, min(1, remainingFraction))
            let usedPercent = (1 - clampedRemaining) * 100
            let resetDate = parseISO8601Date(bucket["reset_time"] as? String)

            let windowType = (bucket["window"] as? String ?? "").lowercased()
            let bucketID = (bucket["id"] as? String ?? "").lowercased()

            if windowType == "5h" || bucketID.hasSuffix("-5h") {
                fiveHour = UsageWindow(usedPercent: usedPercent, windowMinutes: 300, resetsAt: resetDate)
            } else if windowType == "weekly" || bucketID.hasSuffix("-weekly") {
                weekly = UsageWindow(usedPercent: usedPercent, windowMinutes: 10080, resetsAt: resetDate)
            }
        }

        guard fiveHour != nil || weekly != nil else { return nil }
        return UsageSnapshot(fiveHour: fiveHour, weekly: weekly, fetchedAt: fetchedAt)
    }

    private func parseISO8601Date(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }
}

final class UsageBarView: NSView {
    private let fillLayer = CALayer()
    private var value: Double = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        layer?.masksToBounds = true
        fillLayer.cornerRadius = 4
        layer?.addSublayer(fillLayer)
    }

    required init?(coder: NSCoder) { nil }

    func setValue(_ newValue: Double, animated: Bool) {
        value = max(0, min(100, newValue))
        let color: NSColor
        switch value {
        case ...15: color = .systemRed
        case ...35: color = .systemOrange
        default: color = .systemGreen
        }
        fillLayer.backgroundColor = color.cgColor
        if animated {
            let animation = CABasicAnimation(keyPath: "bounds.size.width")
            animation.duration = 0.35
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fillLayer.add(animation, forKey: "width")
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.frame = CGRect(x: 0, y: 0, width: bounds.width * value / 100, height: bounds.height)
        CATransaction.commit()
    }
}

final class UsageRowView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "—")
    private let resetLabel = NSTextField(labelWithString: "正在读取…")
    private let bar = UsageBarView()

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        percentLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        percentLabel.textColor = .labelColor
        percentLabel.alignment = .right
        resetLabel.font = .systemFont(ofSize: 10, weight: .regular)
        resetLabel.textColor = .secondaryLabelColor
        bar.translatesAutoresizingMaskIntoConstraints = false
        [titleLabel, percentLabel, resetLabel, bar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            percentLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            resetLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            resetLabel.trailingAnchor.constraint(lessThanOrEqualTo: percentLabel.leadingAnchor, constant: -8),
            resetLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            bar.heightAnchor.constraint(equalToConstant: 8)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(window: UsageWindow) {
        percentLabel.stringValue = "\(Int(window.remainingPercent.rounded()))%"
        if let date = window.resetsAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm 重置" : "M月d日 HH:mm 重置"
            resetLabel.stringValue = formatter.string(from: date)
        } else {
            resetLabel.stringValue = "重置时间未知"
        }
        bar.setValue(window.remainingPercent, animated: true)
    }
}

final class OverlayContentView: NSVisualEffectView {
    private let fiveHourRow = UsageRowView(title: "5 小时")
    private let weeklyRow = UsageRowView(title: "每周")
    private let statusLabel = NSTextField(labelWithString: "正在连接 Codex…")
    private let refreshButton = NSButton()
    var onRefresh: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        layer?.masksToBounds = true

        let title = NSTextField(labelWithString: "Codex 剩余用量")
        title.font = .systemFont(ofSize: 13, weight: .bold)
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        refreshButton.title = "↻"
        refreshButton.isBordered = false
        refreshButton.font = .systemFont(ofSize: 16, weight: .medium)
        refreshButton.toolTip = "立即刷新"
        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed)

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        [title, statusLabel, refreshButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview($0)
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 23),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            refreshButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            refreshButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            refreshButton.widthAnchor.constraint(equalToConstant: 22),
            statusLabel.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: refreshButton.leadingAnchor, constant: -4),
            statusLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])

        let stack = NSStackView(views: [header, fiveHourRow, weeklyRow])
        stack.orientation = .vertical
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { nil }

    @objc private func refreshPressed() { onRefresh?() }

    func setLoading() {
        statusLabel.stringValue = "正在刷新…"
        refreshButton.isEnabled = false
    }

    func show(snapshot: UsageSnapshot) {
        fiveHourRow.isHidden = snapshot.fiveHour == nil
        weeklyRow.isHidden = snapshot.weekly == nil
        if let window = snapshot.fiveHour { fiveHourRow.update(window: window) }
        if let window = snapshot.weekly { weeklyRow.update(window: window) }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        statusLabel.stringValue = "更新于 \(formatter.string(from: snapshot.fetchedAt))"
        refreshButton.isEnabled = true
    }

    func show(error: Error) {
        statusLabel.stringValue = error.localizedDescription
        refreshButton.isEnabled = true
    }
}

final class OverlayController: NSObject, NSWindowDelegate {
    let panel: NSPanel
    private let content = OverlayContentView(frame: NSRect(x: 0, y: 0, width: 300, height: 145))
    private let service = UsageService()
    private var timer: Timer?
    private var isFetching = false

    override init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 145),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.delegate = self
        panel.contentView = content
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        content.onRefresh = { [weak self] in self?.refresh() }
        restoreOrSetInitialPosition()
    }

    func start() {
        panel.orderFrontRegardless()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func toggleVisibility() {
        panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless()
    }

    func refresh() {
        guard !isFetching else { return }
        isFetching = true
        content.setLoading()
        service.fetch { [weak self] result in
            guard let self else { return }
            self.isFetching = false
            switch result {
            case .success(let snapshot): self.content.show(snapshot: snapshot)
            case .failure(let error): self.content.show(error: error)
            }
        }
    }

    func windowDidMove(_ notification: Notification) {
        let frame = panel.frame
        UserDefaults.standard.set([frame.origin.x, frame.origin.y], forKey: "overlayOrigin")
    }

    private func restoreOrSetInitialPosition() {
        if let origin = UserDefaults.standard.array(forKey: "overlayOrigin") as? [Double], origin.count == 2 {
            panel.setFrameOrigin(NSPoint(x: origin[0], y: origin[1]))
            return
        }
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 24, y: visible.maxY - panel.frame.height - 24))
    }
}

final class MenuBarMeter {
    private struct SlotValues: Equatable {
        var primary: String?
        var secondary: String?
    }

    private weak var button: NSStatusBarButton?
    private let gptIcon: NSImage?
    private let geminiIcon: NSImage?
    private var showGPT = true
    private var showGemini = true
    private var gptValues = SlotValues(primary: "…", secondary: "…")
    private var geminiValues = SlotValues(primary: "…", secondary: "…")
    private var renderedKey: String?

    init(button: NSStatusBarButton, showGPT: Bool = true, showGemini: Bool = true) {
        self.button = button
        self.showGPT = showGPT || !showGemini
        self.showGemini = showGemini
        if let url = Bundle.main.url(forResource: "MenuBarKnot", withExtension: "png") {
            gptIcon = NSImage(contentsOf: url)
        } else {
            gptIcon = NSImage(systemSymbolName: "circle.hexagongrid", accessibilityDescription: "GPT")
        }
        if let image = NSImage(named: NSImage.Name("MenuBarGemini")) {
            geminiIcon = image
        } else if let url = Bundle.main.url(forResource: "MenuBarGemini", withExtension: "png") {
            geminiIcon = NSImage(contentsOf: url)
        } else {
            geminiIcon = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Gemini")
        }
        button.imagePosition = .imageOnly
        render()
    }

    func setVisibility(showGPT: Bool, showGemini: Bool) {
        guard showGPT || showGemini else { return }
        self.showGPT = showGPT
        self.showGemini = showGemini
        render()
    }

    func updateGPT(primary: Double?, secondary: Double?) {
        gptValues = SlotValues(
            primary: primary.map { "\(Int($0.rounded()))%" },
            secondary: secondary.map { "\(Int($0.rounded()))%" }
        )
        render()
    }

    func showGPTError() {
        gptValues = SlotValues(primary: "--%", secondary: "--%")
        render()
    }

    func updateGemini(primary: Double?, secondary: Double?) {
        geminiValues = SlotValues(
            primary: primary.map { "\(Int($0.rounded()))%" },
            secondary: secondary.map { "\(Int($0.rounded()))%" }
        )
        render()
    }

    func showGeminiError() {
        geminiValues = SlotValues(primary: "--%", secondary: "--%")
        render()
    }

    private func render() {
        let key = "\(showGPT)|\(showGemini)||\(gptValues.primary ?? "")|\(gptValues.secondary ?? "")||\(geminiValues.primary ?? "")|\(geminiValues.secondary ?? "")"
        guard key != renderedKey, let button else { return }

        let width: CGFloat = (showGPT && showGemini) ? 146 : 70
        let size = NSSize(width: width, height: 22)
        let image = NSImage(size: size)
        // Rasterize once per value change; the native button handles appearance
        // and selection without snapshotting a custom hierarchy of subviews.
        image.lockFocus()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: NSColor.black
        ]

        if showGPT && showGemini {
            drawSlot(icon: gptIcon, values: gptValues, originX: 0, attributes: attributes)
            NSColor.black.withAlphaComponent(0.28).setFill()
            NSRect(x: 70, y: 4, width: 1, height: 14).fill()
            drawSlot(icon: geminiIcon, values: geminiValues, originX: 77, attributes: attributes)
        } else if showGPT {
            drawSlot(icon: gptIcon, values: gptValues, originX: 0, attributes: attributes)
        } else if showGemini {
            drawSlot(icon: geminiIcon, values: geminiValues, originX: 0, attributes: attributes)
        }

        image.unlockFocus()
        image.isTemplate = true
        button.image = image

        var summaries: [String] = []
        if showGPT { summaries.append(accessibilitySummary(name: "GPT", values: gptValues)) }
        if showGemini { summaries.append(accessibilitySummary(name: "Gemini", values: geminiValues)) }
        button.setAccessibilityLabel("剩余用量，" + summaries.joined(separator: "；"))
        renderedKey = key
    }

    private func drawSlot(icon: NSImage?, values: SlotValues, originX: CGFloat, attributes: [NSAttributedString.Key: Any]) {
        icon?.draw(in: NSRect(x: originX, y: 3, width: 16, height: 16))
        let textX = originX + 19
        if let primary = values.primary {
            ("5h: \(primary)" as NSString).draw(
                at: NSPoint(x: textX, y: values.secondary == nil ? 5 : 10),
                withAttributes: attributes
            )
        }
        if let secondary = values.secondary {
            ("1w: \(secondary)" as NSString).draw(
                at: NSPoint(x: textX, y: values.primary == nil ? 5 : 0),
                withAttributes: attributes
            )
        }
    }

    private func accessibilitySummary(name: String, values: SlotValues) -> String {
        let parts = [
            values.primary.map { "5 小时：\($0)" },
            values.secondary.map { "每周：\($0)" }
        ].compactMap { $0 }
        return "\(name) " + parts.joined(separator: "，")
    }
}

final class MenuInfoItemView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let isHeader: Bool
    private let horizontalPadding: CGFloat = 14
    private let verticalPadding: CGFloat = 3
    private var lastIsDark: Bool?

    init(title: String, isHeader: Bool) {
        self.isHeader = isHeader
        super.init(frame: .zero)
        autoresizingMask = [.width]
        label.font = isHeader
            ? .systemFont(ofSize: 12, weight: .semibold)
            : .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalPadding),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setTitle(title)
        updateColor()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        updateColor()
    }

    func updateColor(for preferredAppearance: NSAppearance? = nil) {
        let appearance = preferredAppearance ?? window?.effectiveAppearance ?? NSApp.effectiveAppearance
        let matched = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        let isDark = (matched == .darkAqua || matched == .vibrantDark)
        guard isDark != lastIsDark else { return }
        lastIsDark = isDark
        let alpha: CGFloat = isHeader ? 0.52 : 0.68
        label.textColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha)
        label.needsDisplay = true
    }

    func setTitle(_ title: String) {
        label.stringValue = title
        let textSize = label.intrinsicContentSize
        frame = NSRect(
            x: 0,
            y: 0,
            width: ceil(textSize.width) + horizontalPadding * 2,
            height: ceil(textSize.height) + verticalPadding * 2
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum PreferenceKey {
        static let showGPT = "display.showGPT"
        static let showGemini = "display.showGemini"
    }

    private let codexService = UsageService()
    private let antigravityService = AntigravityUsageService()
    private var statusItem: NSStatusItem!
    private var meterView: MenuBarMeter!
    private var timer: Timer?
    private var isFetchingCodex = false
    private var isFetchingAntigravity = false

    private var showGPT = true
    private var showGemini = true

    private var gptHeaderMenuItem: NSMenuItem!
    private var gptFiveHourMenuItem: NSMenuItem!
    private var gptWeeklyMenuItem: NSMenuItem!
    private var providerSeparatorMenuItem: NSMenuItem!

    private var geminiHeaderMenuItem: NSMenuItem!
    private var geminiFiveHourMenuItem: NSMenuItem!
    private var geminiWeeklyMenuItem: NSMenuItem!

    private var gptTooltipStatus = "GPT 读取中…"
    private var geminiTooltipStatus = "Gemini 读取中…"
    private var latestCodexSnapshot: UsageSnapshot?
    private var latestCodexError: Error?
    private var latestAntigravitySnapshot: AntigravityUsageSnapshot?
    private var latestAntigravityError: Error?

    private var aboutPanel: NSPanel?
    private var gptCheckBox: NSButton?
    private var geminiCheckBox: NSButton?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        loadDisplayPreferences()
        configureStatusItem()
        applyDisplayPreferences()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func loadDisplayPreferences() {
        let defaults = UserDefaults.standard
        let storedGPT = defaults.object(forKey: PreferenceKey.showGPT) as? Bool ?? true
        let storedGemini = defaults.object(forKey: PreferenceKey.showGemini) as? Bool ?? true
        if !storedGPT && !storedGemini {
            showGPT = true
            showGemini = true
        } else {
            showGPT = storedGPT
            showGemini = storedGemini
        }
    }

    private func saveDisplayPreferences() {
        let defaults = UserDefaults.standard
        defaults.set(showGPT, forKey: PreferenceKey.showGPT)
        defaults.set(showGemini, forKey: PreferenceKey.showGemini)
    }

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.title = ""
        meterView = MenuBarMeter(button: button, showGPT: showGPT, showGemini: showGemini)
        updateToolTip()

        let menu = NSMenu()
        menu.delegate = self

        gptHeaderMenuItem = makeMenuInfoItem(title: "GPT (Codex)", isHeader: true)
        gptFiveHourMenuItem = makeMenuInfoItem(title: "5 小时剩余：正在读取…", isHeader: false)
        gptWeeklyMenuItem = makeMenuInfoItem(title: "每周剩余：正在读取…", isHeader: false)
        menu.addItem(gptHeaderMenuItem)
        menu.addItem(gptFiveHourMenuItem)
        menu.addItem(gptWeeklyMenuItem)

        providerSeparatorMenuItem = .separator()
        menu.addItem(providerSeparatorMenuItem)

        geminiHeaderMenuItem = makeMenuInfoItem(title: "Gemini (Antigravity)", isHeader: true)
        geminiFiveHourMenuItem = makeMenuInfoItem(title: "5 小时剩余：正在读取…", isHeader: false)
        geminiWeeklyMenuItem = makeMenuInfoItem(title: "每周剩余：正在读取…", isHeader: false)
        menu.addItem(geminiHeaderMenuItem)
        menu.addItem(geminiFiveHourMenuItem)
        menu.addItem(geminiWeeklyMenuItem)

        menu.addItem(.separator())
        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(.separator())
        let aboutItem = NSMenuItem(title: "关于 Mini 用量条", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)
        menu.addItem(NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func showAbout() {
        // Wait for menu tracking to finish before bringing the panel forward.
        DispatchQueue.main.async { [weak self] in
            self?.presentAboutPanel()
        }
    }

    private func presentAboutPanel() {
        if aboutPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 290),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            panel.title = "关于 Mini 用量条"
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

            let title = NSTextField(labelWithString: "Mini 用量条")
            title.font = .boldSystemFont(ofSize: 20)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            let versionText = build.map { "版本 \(version) (\($0))" } ?? "版本 \(version)"
            let versionLabel = NSTextField(labelWithString: versionText)
            versionLabel.textColor = .secondaryLabelColor
            let developer = NSTextField(labelWithString: "开发者：Carl Zhang")
            let github = NSButton(title: "github.com/carlzhang123", target: self, action: #selector(openDeveloperGitHub))
            github.bezelStyle = .rounded

            let divider = NSBox()
            divider.boxType = .separator
            divider.translatesAutoresizingMaskIntoConstraints = false
            divider.widthAnchor.constraint(equalToConstant: 260).isActive = true

            let configTitle = NSTextField(labelWithString: "菜单栏显示（可单选或双选）")
            configTitle.font = .systemFont(ofSize: 12, weight: .semibold)
            configTitle.textColor = .secondaryLabelColor

            let gptToggle = NSButton(
                checkboxWithTitle: "显示 GPT (Codex)",
                target: self,
                action: #selector(displayPreferenceChanged(_:))
            )
            let geminiToggle = NSButton(
                checkboxWithTitle: "显示 Gemini (Antigravity)",
                target: self,
                action: #selector(displayPreferenceChanged(_:))
            )
            gptCheckBox = gptToggle
            geminiCheckBox = geminiToggle

            let togglesStack = NSStackView(views: [gptToggle, geminiToggle])
            togglesStack.orientation = .vertical
            togglesStack.alignment = .leading
            togglesStack.spacing = 8

            let stack = NSStackView(views: [
                title,
                versionLabel,
                developer,
                github,
                divider,
                configTitle,
                togglesStack
            ])
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 10
            stack.setCustomSpacing(14, after: github)
            stack.setCustomSpacing(12, after: divider)
            stack.translatesAutoresizingMaskIntoConstraints = false
            if let contentView = panel.contentView {
                contentView.addSubview(stack)
                NSLayoutConstraint.activate([
                    stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
                    stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                    stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 20),
                    stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -20)
                ])
            }
            aboutPanel = panel
        }

        syncPreferenceControls()

        guard let aboutPanel else { return }
        if !aboutPanel.isVisible {
            aboutPanel.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        aboutPanel.makeKeyAndOrderFront(nil)
        aboutPanel.orderFrontRegardless()
    }

    private func syncPreferenceControls() {
        gptCheckBox?.state = showGPT ? .on : .off
        geminiCheckBox?.state = showGemini ? .on : .off
        // Prevent unchecking the last remaining enabled provider.
        gptCheckBox?.isEnabled = showGemini
        geminiCheckBox?.isEnabled = showGPT
        gptCheckBox?.toolTip = showGemini ? nil : "至少需要保留显示一项"
        geminiCheckBox?.toolTip = showGPT ? nil : "至少需要保留显示一项"
    }

    @objc private func displayPreferenceChanged(_ sender: NSButton) {
        let newShowGPT = (gptCheckBox?.state == .on)
        let newShowGemini = (geminiCheckBox?.state == .on)
        guard newShowGPT || newShowGemini else {
            sender.state = .on
            syncPreferenceControls()
            return
        }

        let enabledGPT = !showGPT && newShowGPT
        let enabledGemini = !showGemini && newShowGemini

        showGPT = newShowGPT
        showGemini = newShowGemini
        saveDisplayPreferences()
        syncPreferenceControls()
        applyDisplayPreferences()

        if enabledGPT {
            refreshCodex()
        }
        if enabledGemini {
            refreshAntigravity()
        }
    }

    private func applyDisplayPreferences() {
        meterView.setVisibility(showGPT: showGPT, showGemini: showGemini)
        providerSeparatorMenuItem.isHidden = !(showGPT && showGemini)
        updateCodexMenuItems()
        updateAntigravityMenuItems()
        updateToolTip()
    }

    @objc private func openDeveloperGitHub() {
        guard let url = URL(string: "https://github.com/carlzhang123") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func refresh() {
        if showGPT {
            refreshCodex()
        }
        if showGemini {
            refreshAntigravity()
        }
    }

    private func refreshCodex() {
        guard !isFetchingCodex else { return }
        isFetchingCodex = true
        codexService.fetch { [weak self] result in
            guard let self else { return }
            self.isFetchingCodex = false
            switch result {
            case .success(let snapshot):
                self.latestCodexSnapshot = snapshot
                self.latestCodexError = nil
                self.meterView.updateGPT(
                    primary: snapshot.fiveHour?.remainingPercent,
                    secondary: snapshot.weekly?.remainingPercent
                )
                self.gptTooltipStatus = "GPT 更新于 \(self.shortTime(snapshot.fetchedAt))"
            case .failure(let error):
                self.latestCodexError = error
                self.meterView.showGPTError()
                self.gptTooltipStatus = "GPT \(error.localizedDescription)"
            }
            self.updateCodexMenuItems()
            self.updateToolTip()
        }
    }

    private func refreshAntigravity() {
        guard !isFetchingAntigravity else { return }
        isFetchingAntigravity = true
        antigravityService.fetch { [weak self] result in
            guard let self else { return }
            self.isFetchingAntigravity = false
            switch result {
            case .success(let snapshot):
                // Store full snapshot including thirdParty (Claude & GPT) for future display.
                self.latestAntigravitySnapshot = snapshot
                self.latestAntigravityError = nil
                if let gemini = snapshot.gemini {
                    self.meterView.updateGemini(
                        primary: gemini.fiveHour?.remainingPercent,
                        secondary: gemini.weekly?.remainingPercent
                    )
                    self.geminiTooltipStatus = "Gemini 更新于 \(self.shortTime(snapshot.fetchedAt))"
                } else {
                    self.meterView.showGeminiError()
                    self.geminiTooltipStatus = "Gemini 未获取到配额数据"
                }
            case .failure(let error):
                self.latestAntigravityError = error
                self.meterView.showGeminiError()
                self.geminiTooltipStatus = "Gemini \(error.localizedDescription)"
            }
            self.updateAntigravityMenuItems()
            self.updateToolTip()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        let appearance = NSApp.effectiveAppearance
        for item in menu.items {
            (item.view as? MenuInfoItemView)?.updateColor(for: appearance)
        }
    }

    private func makeMenuInfoItem(title: String, isHeader: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.view = MenuInfoItemView(title: title, isHeader: isHeader)
        return item
    }

    private func setMenuInfoTitle(_ item: NSMenuItem, title: String) {
        item.title = title
        (item.view as? MenuInfoItemView)?.setTitle(title)
    }

    private func updateCodexMenuItems() {
        gptHeaderMenuItem.isHidden = !showGPT
        guard showGPT else {
            gptFiveHourMenuItem.isHidden = true
            gptWeeklyMenuItem.isHidden = true
            return
        }
        if let error = latestCodexError {
            gptFiveHourMenuItem.isHidden = false
            gptWeeklyMenuItem.isHidden = false
            setMenuInfoTitle(gptFiveHourMenuItem, title: "读取失败：\(error.localizedDescription)")
            setMenuInfoTitle(gptWeeklyMenuItem, title: "请确认 ChatGPT 已登录")
        } else if let snapshot = latestCodexSnapshot {
            gptFiveHourMenuItem.isHidden = snapshot.fiveHour == nil
            gptWeeklyMenuItem.isHidden = snapshot.weekly == nil
            if let window = snapshot.fiveHour {
                setMenuInfoTitle(gptFiveHourMenuItem, title: menuDescription(prefix: "5 小时剩余", window: window))
            }
            if let window = snapshot.weekly {
                setMenuInfoTitle(gptWeeklyMenuItem, title: menuDescription(prefix: "每周剩余", window: window))
            }
        } else {
            gptFiveHourMenuItem.isHidden = false
            gptWeeklyMenuItem.isHidden = false
            setMenuInfoTitle(gptFiveHourMenuItem, title: "5 小时剩余：正在读取…")
            setMenuInfoTitle(gptWeeklyMenuItem, title: "每周剩余：正在读取…")
        }
    }

    private func updateAntigravityMenuItems() {
        geminiHeaderMenuItem.isHidden = !showGemini
        guard showGemini else {
            geminiFiveHourMenuItem.isHidden = true
            geminiWeeklyMenuItem.isHidden = true
            return
        }
        if let error = latestAntigravityError {
            geminiFiveHourMenuItem.isHidden = false
            geminiWeeklyMenuItem.isHidden = false
            setMenuInfoTitle(geminiFiveHourMenuItem, title: "读取失败：\(error.localizedDescription)")
            setMenuInfoTitle(geminiWeeklyMenuItem, title: "请确认 Antigravity 已登录")
        } else if let snapshot = latestAntigravitySnapshot {
            if let gemini = snapshot.gemini {
                geminiFiveHourMenuItem.isHidden = gemini.fiveHour == nil
                geminiWeeklyMenuItem.isHidden = gemini.weekly == nil
                if let window = gemini.fiveHour {
                    setMenuInfoTitle(geminiFiveHourMenuItem, title: menuDescription(prefix: "5 小时剩余", window: window))
                }
                if let window = gemini.weekly {
                    setMenuInfoTitle(geminiWeeklyMenuItem, title: menuDescription(prefix: "每周剩余", window: window))
                }
            } else {
                geminiFiveHourMenuItem.isHidden = false
                geminiWeeklyMenuItem.isHidden = true
                setMenuInfoTitle(geminiFiveHourMenuItem, title: "未获取到 Gemini 配额数据")
            }
        } else {
            geminiFiveHourMenuItem.isHidden = false
            geminiWeeklyMenuItem.isHidden = false
            setMenuInfoTitle(geminiFiveHourMenuItem, title: "5 小时剩余：正在读取…")
            setMenuInfoTitle(geminiWeeklyMenuItem, title: "每周剩余：正在读取…")
        }
    }

    private func updateToolTip() {
        var parts: [String] = []
        if showGPT { parts.append(gptTooltipStatus) }
        if showGemini { parts.append(geminiTooltipStatus) }
        statusItem.button?.toolTip = parts.joined(separator: " · ")
    }

    private func menuDescription(prefix: String, window: UsageWindow) -> String {
        let percent = Int(window.remainingPercent.rounded())
        guard let reset = window.resetsAt else { return "\(prefix)：\(percent)%" }
        return "\(prefix)：\(percent)% · \(shortTime(reset)) 重置"
    }

    private func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
