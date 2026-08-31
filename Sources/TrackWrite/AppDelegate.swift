import AppKit
import ApplicationServices
import ServiceManagement
import TrackpadBridge

final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let keyEventTapCallback: CGEventTapCallBack = {
        _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let delegate = Unmanaged<AppDelegate>
            .fromOpaque(userInfo)
            .takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = delegate.keyEventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        if delegate.shouldSuppressPointerEvent(type) {
            return nil
        }
        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }
        return delegate.consumeTappedKeyEvent(event)
            ? nil
            : Unmanaged.passUnretained(event)
    }

    private static let fourFingerTapCallback: @convention(c) () -> Void = {
        NotificationCenter.default.post(name: .fourFingerTapDetected, object: nil)
    }

    private static let strokeCallback:
        @convention(c) (Int32, Float, Float, Float, Double) -> Void = {
            phase, x, y, pressure, timestamp in
            NotificationCenter.default.post(
                name: .trackpadStrokeEvent,
                object: nil,
                userInfo: [
                    "phase": phase,
                    "x": x,
                    "y": y,
                    "pressure": pressure,
                    "timestamp": timestamp,
                ]
            )
        }

    private let launchAtLoginConfiguredKey = "LaunchAtLoginConfigured"
    private let focusedTextTarget = FocusedTextTarget()
    private lazy var candidatePanel = CandidatePanel()
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var handwritingIsActive = false
    private var points: [TWHandwritingPoint] = []
    private var currentStrokeIndex = -1
    private var recognitionWorkItem: DispatchWorkItem?
    private var candidates: [String] = []
    private var previewStrokes: [[CGPoint]] = []
    private var cursorIsHidden = false
    private var cursorRestorePoint: CGPoint?
    private var candidateTouch:
        (index: Int?, isDelete: Bool, start: CGPoint, beganAt: Double)?
    private var candidateSwipeStartX: CGFloat?
    private var handwritingIsPaused = false
    private var keyEventTap: CFMachPort?
    private var keyEventTapSource: CFRunLoopSource?
    private var inputApplication: NSRunningApplication?
    private let recognitionQueue = DispatchQueue(
        label: "com.local.TrackWrite.core-handwriting",
        qos: .userInitiated
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureDefaultLaunchAtLogin()
        configureStatusItem()
        configureCandidatePanel()
        installKeyEventTapIfPossible()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(toggleHandwriting),
            name: .fourFingerTapDetected,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStrokeEvent(_:)),
            name: .trackpadStrokeEvent,
            object: nil
        )

        if !TWStartTrackpadMonitor(
            Self.fourFingerTapCallback,
            Self.strokeCallback
        ) {
            toggleItem.title = "触控板监听不可用"
            toggleItem.isEnabled = false
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        TWSetHandwritingCaptureEnabled(false)
        showCursorIfNeeded()
        if let keyEventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), keyEventTapSource, .commonModes)
        }
        if let keyEventTap {
            CFMachPortInvalidate(keyEventTap)
        }
        TWStopFourFingerTapMonitor()
        NotificationCenter.default.removeObserver(self)
    }

    private func configureCandidatePanel() {
        candidatePanel.onCandidateSelected = { [weak self] index in
            self?.commitCandidate(at: index)
        }
        candidatePanel.onResume = { [weak self] in
            self?.resumeHandwriting()
        }
        candidatePanel.onClose = { [weak self] in
            self?.deactivateHandwriting()
        }
        candidatePanel.onDelete = { [weak self] in
            self?.deleteLastStrokeOrCharacter()
        }
        candidatePanel.onSpace = { [weak self] in
            guard self?.refreshFocusedTextTarget() == true else { return }
            _ = self?.focusedTextTarget.insertSpace()
            self?.resetForNextCharacter()
        }
        candidatePanel.onReturn = { [weak self] in
            guard self?.refreshFocusedTextTarget() == true else { return }
            _ = self?.focusedTextTarget.insertNewline()
            self?.resetForNextCharacter()
        }
    }

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "scribble.variable",
            accessibilityDescription: "触写"
        )

        let menu = NSMenu()
        toggleItem = NSMenuItem(
            title: "启动触控板手写（四指点按）",
            action: #selector(toggleHandwriting),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        launchAtLoginItem = NSMenuItem(
            title: "开机时自动启动",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)
        updateLaunchAtLoginItem()
        menu.addItem(.separator())

        menu.addItem(
            withTitle: "退出触写",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        statusItem.menu = menu
    }

    @objc private func toggleHandwriting() {
        handwritingIsActive ? deactivateHandwriting() : activateHandwriting()
    }

    private func activateHandwriting() {
        requestAccessibilityPermissionIfNeeded()
        installKeyEventTapIfPossible()
        for delay in [0.5, 1.5, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard self.handwritingIsActive else { return }
                self.installKeyEventTapIfPossible()
            }
        }
        focusedTextTarget.clear()
        inputApplication = nil
        guard refreshFocusedTextTarget() else {
            NSSound.beep()
            return
        }
        candidatePanel.setInputGeometry(
            controlRect: focusedTextTarget.focusedControlAppKitRect(),
            caretPoint: focusedTextTarget.caretAppKitPoint()
        )
        points.removeAll()
        candidates.removeAll()
        previewStrokes.removeAll()
        currentStrokeIndex = -1
        handwritingIsPaused = false
        handwritingIsActive = true
        TWSetHandwritingCaptureEnabled(true)
        candidatePanel.updatePreview(strokes: [])
        candidatePanel.showCandidates([])
        candidatePanel.showListening()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard self.handwritingIsActive, !self.handwritingIsPaused else { return }
            self.hideCursorAtInputCaret()
        }
        updateToggleAppearance()
    }

    private func deactivateHandwriting() {
        recognitionWorkItem?.cancel()
        TWSetHandwritingCaptureEnabled(false)
        handwritingIsActive = false
        handwritingIsPaused = false
        points.removeAll()
        candidates.removeAll()
        previewStrokes.removeAll()
        showCursorIfNeeded()
        candidatePanel.updatePreview(strokes: [])
        candidatePanel.orderOut(nil)
        inputApplication?.activate(options: [.activateIgnoringOtherApps])
        inputApplication = nil
        focusedTextTarget.clear()
        updateToggleAppearance()
    }

    @objc private func handleStrokeEvent(_ notification: Notification) {
        guard handwritingIsActive,
              let info = notification.userInfo,
              let phase = info["phase"] as? Int32,
              let x = info["x"] as? Float,
              let y = info["y"] as? Float,
              let timestamp = info["timestamp"] as? Double
        else { return }

        let rawPoint = CGPoint(x: CGFloat(x), y: CGFloat(y))
        if (phase == 0 || phase == 1 || phase == 2), cursorIsHidden {
            TWReassertSystemCursorHidden()
        }
        if phase == 10 {
            candidateSwipeStartX = rawPoint.x
            return
        }
        if phase == 11, let startX = candidateSwipeStartX {
            let delta = rawPoint.x - startX
            if abs(delta) >= 0.075 {
                candidatePanel.scrollCandidates(by: delta < 0 ? 1 : -1)
                candidateSwipeStartX = rawPoint.x
            }
            return
        }
        if phase == 12 {
            candidateSwipeStartX = nil
            return
        }

        if phase == 0, y >= 0.82 {
            let isDelete = candidatePanel.isDelete(atNormalizedX: rawPoint.x)
            let index = isDelete
                ? nil
                : candidatePanel.candidateIndex(atNormalizedX: rawPoint.x)
            candidateTouch = (index, isDelete, rawPoint, timestamp)
            candidatePanel.highlightCandidate(at: index, delete: isDelete)
            return
        }
        if let touch = candidateTouch {
            if phase == 3 {
                candidateTouch = nil
                candidatePanel.highlightCandidate(at: nil, delete: false)
                return
            }
            if phase == 1, rawPoint.y < 0.82 {
                // A touch that starts in the candidate bar becomes a normal
                // stroke as soon as it moves down into the writing surface.
                candidateTouch = nil
                candidatePanel.highlightCandidate(at: nil, delete: false)
                currentStrokeIndex += 1
                previewStrokes.append([])
                appendHandwritingPoint(
                    x: x,
                    y: y,
                    timestamp: timestamp
                )
                return
            }
            if phase == 2 {
                candidateTouch = nil
                candidatePanel.highlightCandidate(at: nil, delete: false)
                let movement = hypot(
                    rawPoint.x - touch.start.x,
                    rawPoint.y - touch.start.y
                )
                guard movement <= 0.06 else { return }
                if touch.isDelete {
                    if timestamp - touch.beganAt >= 0.65 {
                        resetForNextCharacter()
                    } else {
                        deleteLastStrokeOrCharacter()
                    }
                } else if let index = touch.index {
                    commitCandidate(at: index)
                }
            }
            return
        }

        if phase == 0 {
            currentStrokeIndex += 1
            previewStrokes.append([])
        }
        if phase == 3 {
            if currentStrokeIndex >= 0 {
                points.removeAll { $0.strokeIndex == currentStrokeIndex }
                if !previewStrokes.isEmpty {
                    previewStrokes.removeLast()
                }
            }
            candidatePanel.updatePreview(strokes: previewStrokes)
            return
        }
        guard phase == 0 || phase == 1 || phase == 2 else { return }

        appendHandwritingPoint(
            x: x,
            y: y,
            timestamp: timestamp
        )
    }

    private func appendHandwritingPoint(
        x: Float,
        y: Float,
        timestamp: Double
    ) {
        points.append(
            TWHandwritingPoint(
                x: x,
                y: 1 - y,
                strokeIndex: Int32(currentStrokeIndex),
                timestamp: timestamp
            )
        )
        if !previewStrokes.isEmpty {
            previewStrokes[previewStrokes.count - 1].append(
                CGPoint(x: CGFloat(x), y: CGFloat(y))
            )
        }
        candidatePanel.updatePreview(strokes: previewStrokes)
        candidatePanel.showWriting(strokeCount: currentStrokeIndex + 1)
        scheduleRecognition()
    }

    private func scheduleRecognition() {
        recognitionWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.recognizeNow() }
        recognitionWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: item)
    }

    private func recognizeNow() {
        guard !points.isEmpty else { return }
        candidatePanel.showRecognizing()
        let snapshot = points

        recognitionQueue.async {
            let result: [String] = snapshot.withUnsafeBufferPointer { buffer in
                guard let jsonPointer = TWRecognizeHandwriting(
                    buffer.baseAddress,
                    Int32(buffer.count),
                    24
                ) else { return [] }
                defer { TWFreeRecognitionString(jsonPointer) }
                let data = Data(String(cString: jsonPointer).utf8)
                return (try? JSONDecoder().decode([String].self, from: data)) ?? []
            }

            DispatchQueue.main.async {
                guard self.handwritingIsActive, self.points.count == snapshot.count else {
                    return
                }
                self.candidates = result
                self.candidatePanel.showCandidates(result)
            }
        }
    }

    private func commitCandidate(at index: Int) {
        guard candidates.indices.contains(index) else { return }
        guard refreshFocusedTextTarget() else {
            NSSound.beep()
            return
        }
        if focusedTextTarget.insert(candidates[index]) {
            resetForNextCharacter()
            if let inputApplication {
                _ = focusedTextTarget.captureFocusedTextControl(
                    expectedOwnerPID: inputApplication.processIdentifier
                )
            }
            candidatePanel.setInputGeometry(
                controlRect: focusedTextTarget.focusedControlAppKitRect(),
                caretPoint: focusedTextTarget.caretAppKitPoint()
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                guard self.handwritingIsActive, !self.handwritingIsPaused else { return }
                self.hideCursorAtInputCaret(force: true)
            }
        }
    }

    private func resetForNextCharacter() {
        points.removeAll()
        candidates.removeAll()
        previewStrokes.removeAll()
        currentStrokeIndex = -1
        candidateTouch = nil
        candidateSwipeStartX = nil
        candidatePanel.updatePreview(strokes: [])
        candidatePanel.showCandidates([])
        candidatePanel.showListening()
    }

    private func consumeTappedKeyEvent(_ event: CGEvent) -> Bool {
        guard handwritingIsActive else { return false }
        let keyCode = CGKeyCode(
            event.getIntegerValueField(.keyboardEventKeycode)
        )
        if handwritingIsPaused {
            guard keyCode == 53 else { return false }
            handleEscapeKey()
            return true
        }

        switch keyCode {
        case 53:
            handleEscapeKey()
            return true
        case 49:
            resetForNextCharacter()
            return false
        case 36, 76:
            resetForNextCharacter()
            return false
        case 51, 117:
            guard currentStrokeIndex >= 0 else { return false }
            deleteLastStrokeOrCharacter()
            return true
        default:
            return false
        }
    }

    private func shouldSuppressPointerEvent(_ type: CGEventType) -> Bool {
        guard handwritingIsActive, !handwritingIsPaused else { return false }
        switch type {
        case .mouseMoved,
             .leftMouseDown,
             .leftMouseUp,
             .leftMouseDragged,
             .rightMouseDown,
             .rightMouseUp,
             .rightMouseDragged,
             .otherMouseDown,
             .otherMouseUp,
             .otherMouseDragged,
             .scrollWheel:
            return true
        default:
            return false
        }
    }

    private func installKeyEventTapIfPossible() {
        guard keyEventTap == nil, AXIsProcessTrusted() else { return }
        let interceptedTypes: [CGEventType] = [
            .keyDown,
            .mouseMoved,
            .leftMouseDown,
            .leftMouseUp,
            .leftMouseDragged,
            .rightMouseDown,
            .rightMouseUp,
            .rightMouseDragged,
            .otherMouseDown,
            .otherMouseUp,
            .otherMouseDragged,
            .scrollWheel,
        ]
        let mask = interceptedTypes.reduce(CGEventMask(0)) {
            $0 | (CGEventMask(1) << $1.rawValue)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.keyEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            tap,
            0
        ) else {
            CFMachPortInvalidate(tap)
            return
        }
        keyEventTap = tap
        keyEventTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handleEscapeKey() {
        if handwritingIsPaused {
            deactivateHandwriting()
        } else {
            handwritingIsPaused = true
            TWSetHandwritingCaptureEnabled(false)
            showCursorIfNeeded()
            candidatePanel.showPaused()
            inputApplication?.activate(options: [.activateIgnoringOtherApps])
        }
    }

    private func resumeHandwriting() {
        guard handwritingIsActive, handwritingIsPaused else { return }
        handwritingIsPaused = false
        inputApplication?.activate(options: [.activateIgnoringOtherApps])
        TWSetHandwritingCaptureEnabled(true)
        candidatePanel.showListening()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard self.handwritingIsActive, !self.handwritingIsPaused else { return }
            self.hideCursorAtInputCaret()
        }
    }

    private func deleteLastStrokeOrCharacter() {
        if currentStrokeIndex >= 0 {
            let index = currentStrokeIndex
            points.removeAll { $0.strokeIndex == index }
            if !previewStrokes.isEmpty {
                previewStrokes.removeLast()
            }
            currentStrokeIndex -= 1
            candidates.removeAll()
            candidatePanel.updatePreview(strokes: previewStrokes)
            candidatePanel.showCandidates([])
            if points.isEmpty {
                candidatePanel.showListening()
            } else {
                scheduleRecognition()
            }
        } else {
            guard refreshFocusedTextTarget() else {
                NSSound.beep()
                return
            }
            _ = focusedTextTarget.deleteBackward()
        }
    }

    @discardableResult
    private func refreshFocusedTextTarget() -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmost = NSWorkspace.shared.frontmostApplication
        let application: NSRunningApplication?

        if let frontmost, frontmost.processIdentifier != ownPID {
            application = frontmost
        } else if let inputApplication,
                  inputApplication.processIdentifier != ownPID,
                  !inputApplication.isTerminated {
            application = inputApplication
        } else {
            application = nil
        }

        guard let application else {
            focusedTextTarget.clear()
            inputApplication = nil
            return false
        }

        inputApplication = application
        _ = focusedTextTarget.captureFocusedTextControl(
            expectedOwnerPID: application.processIdentifier
        )
        return true
    }

    private func requestAccessibilityPermissionIfNeeded() {
        guard !AXIsProcessTrusted() else { return }
        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    private func hideCursorIfNeeded() {
        guard !cursorIsHidden else { return }
        TWHideSystemCursor()
        cursorIsHidden = true
    }

    private func hideCursorAtInputCaret(force: Bool = false) {
        let point =
            focusedTextTarget.caretScreenPoint() ??
            cursorRestorePoint ??
            CGEvent(source: nil)?.location
        if let point, isPointOnActiveDisplay(point) {
            cursorRestorePoint = point
            CGWarpMouseCursorPosition(point)
        }
        if force, cursorIsHidden {
            TWReassertSystemCursorHidden()
        } else {
            hideCursorIfNeeded()
        }
        if let point, isPointOnActiveDisplay(point) {
            // Associating the cursor can apply a stale hardware location.
            // Reapply the input caret position after hiding/reasserting.
            CGWarpMouseCursorPosition(point)
        }
    }

    private func showCursorIfNeeded() {
        guard cursorIsHidden else { return }
        let restorePoint =
            candidatePanel.centerQuartzScreenPoint() ??
            cursorRestorePoint
        if let restorePoint, isPointOnActiveDisplay(restorePoint) {
            // Always restore at the handwriting panel center. Position it
            // while hidden so closing the panel cannot expose a visible jump.
            CGWarpMouseCursorPosition(restorePoint)
        }
        TWShowSystemCursor()
        cursorIsHidden = false

        if let restorePoint, isPointOnActiveDisplay(restorePoint) {
            CGWarpMouseCursorPosition(restorePoint)
        }
        cursorRestorePoint = nil
    }

    private func isPointOnActiveDisplay(_ point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        var display = CGDirectDisplayID()
        var displayCount: UInt32 = 0
        return CGGetDisplaysWithPoint(
            point,
            1,
            &display,
            &displayCount
        ) == .success && displayCount > 0
    }

    private func updateToggleAppearance() {
        toggleItem.title = handwritingIsActive
            ? "关闭触控板手写（四指点按）"
            : "启动触控板手写（四指点按）"
        statusItem.button?.contentTintColor = handwritingIsActive
            ? .controlAccentColor
            : nil
    }

    private func configureDefaultLaunchAtLogin() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: launchAtLoginConfiguredKey) else { return }
        do {
            try SMAppService.mainApp.register()
            defaults.set(true, forKey: launchAtLoginConfiguredKey)
        } catch {
            NSLog("无法注册开机自启：\(error.localizedDescription)")
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            UserDefaults.standard.set(true, forKey: launchAtLoginConfiguredKey)
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法更改开机自启设置"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        updateLaunchAtLoginItem()
    }

    private func updateLaunchAtLoginItem() {
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

private extension Notification.Name {
    static let fourFingerTapDetected = Notification.Name(
        "TrackWrite.fourFingerTapDetected"
    )
    static let trackpadStrokeEvent = Notification.Name(
        "TrackWrite.trackpadStrokeEvent"
    )
}
