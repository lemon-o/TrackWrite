import AppKit

final class CandidatePanel: NSPanel {
    var onCandidateSelected: ((Int) -> Void)?
    var onClose: (() -> Void)?
    var onDelete: (() -> Void)?
    var onSpace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onResume: (() -> Void)?

    private let handwritingView = NativeHandwritingView(frame: .zero)
    private var isPaused = false
    private var inputControlRect: NSRect?
    private var inputCaretPoint: NSPoint?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 622, height: 450),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configureWindow()
        configureContent()
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func configureWindow() {
        // Keep the handwriting surface above full-screen application windows,
        // while remaining below the actual screen saver / lock screen.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        worksWhenModal = true
    }

    private func configureContent() {
        contentView = handwritingView
    }

    func updatePreview(strokes: [[CGPoint]]) {
        handwritingView.strokes = strokes
    }

    func setInputGeometry(controlRect: NSRect?, caretPoint: NSPoint?) {
        inputControlRect = controlRect
        inputCaretPoint = caretPoint
        if isVisible {
            positionPanel()
        }
    }

    func showListening() {
        isPaused = false
        handwritingView.isPaused = false
        present()
    }

    func showWriting(strokeCount: Int) {
        handwritingView.isPaused = false
        present()
    }

    func showRecognizing() {}

    func showCandidates(_ candidates: [String]) {
        handwritingView.setCandidates(candidates)
    }

    func showPaused() {
        isPaused = true
        handwritingView.isPaused = true
    }

    func candidateIndex(atNormalizedX x: CGFloat) -> Int? {
        handwritingView.candidateIndex(atNormalizedX: x)
    }

    func isDelete(atNormalizedX x: CGFloat) -> Bool {
        handwritingView.isDelete(atNormalizedX: x)
    }

    func scrollCandidates(by pageDelta: Int) {
        handwritingView.scrollCandidates(by: pageDelta)
    }

    func centerQuartzScreenPoint() -> CGPoint? {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        guard let targetScreen =
                screen ??
                NSScreen.screens.first(where: { $0.frame.contains(center) }),
              let displayNumber = targetScreen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
              ] as? NSNumber
        else {
            return nil
        }
        let displayBounds = CGDisplayBounds(
            CGDirectDisplayID(displayNumber.uint32Value)
        )
        return CGPoint(
            x: displayBounds.minX + center.x - targetScreen.frame.minX,
            y: displayBounds.minY + targetScreen.frame.maxY - center.y
        )
    }

    override func sendEvent(_ event: NSEvent) {
        if isPaused, event.type == .leftMouseDown {
            isPaused = false
            onResume?()
            return
        }
        super.sendEvent(event)
    }

    func highlightCandidate(at index: Int?, delete: Bool) {
        handwritingView.highlightedCandidate = index
        handwritingView.deleteIsHighlighted = delete
    }

    private func present() {
        positionPanel()
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        orderFrontRegardless()
    }

    @objc private func activeSpaceDidChange() {
        guard isVisible else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.positionPanel()
            self.level = NSWindow.Level(
                rawValue: NSWindow.Level.screenSaver.rawValue - 1
            )
            self.orderFrontRegardless()
        }
    }

    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        let referencePoint =
            inputCaretPoint ??
            inputControlRect.map { NSPoint(x: $0.midX, y: $0.midY) } ??
            mouse
        let screen =
            NSScreen.screens.first(where: { $0.frame.contains(referencePoint) }) ??
            NSScreen.main
        guard let frame = screen?.visibleFrame else {
            return
        }

        let baseSize = NSSize(width: 520, height: 376)
        let safeFrame = frame.insetBy(dx: 16, dy: 16)
        let screenScale = min(
            1,
            safeFrame.width / baseSize.width,
            safeFrame.height / baseSize.height
        )
        var panelSize = NSSize(
            width: baseSize.width * screenScale,
            height: baseSize.height * screenScale
        )
        var origin = NSPoint(
            x: safeFrame.midX - panelSize.width / 2,
            y: safeFrame.minY
        )

        var avoidanceRect = inputControlRect
        if avoidanceRect == nil {
            let fallback = inputCaretPoint ?? mouse
            avoidanceRect = NSRect(
                x: fallback.x - 130,
                y: fallback.y - 30,
                width: 260,
                height: 60
            )
        }
        if var avoided = avoidanceRect {
            if avoided.width > frame.width * 0.75 ||
                avoided.height > frame.height * 0.30 {
                let caret = inputCaretPoint ??
                    NSPoint(x: avoided.midX, y: avoided.midY)
                avoided = NSRect(
                    x: caret.x - 130,
                    y: caret.y - 30,
                    width: 260,
                    height: 60
                )
            }
            avoided = avoided.intersection(frame)
            if !avoided.isNull, !avoided.isEmpty {
                let gap: CGFloat = 14
                enum Side { case below, above, right, left }
                let options: [(Side, CGFloat)] = [
                    (
                        .below,
                        min(
                            screenScale,
                            max(0, avoided.minY - safeFrame.minY - gap) /
                                baseSize.height
                        )
                    ),
                    (
                        .above,
                        min(
                            screenScale,
                            max(0, safeFrame.maxY - avoided.maxY - gap) /
                                baseSize.height
                        )
                    ),
                    (
                        .right,
                        min(
                            screenScale,
                            max(0, safeFrame.maxX - avoided.maxX - gap) /
                                baseSize.width
                        )
                    ),
                    (
                        .left,
                        min(
                            screenScale,
                            max(0, avoided.minX - safeFrame.minX - gap) /
                                baseSize.width
                        )
                    ),
                ]
                if let choice = options.enumerated().max(by: {
                    if abs($0.element.1 - $1.element.1) < 0.001 {
                        return $0.offset > $1.offset
                    }
                    return $0.element.1 < $1.element.1
                })?.element {
                    let scale = max(0.35, choice.1)
                    panelSize = NSSize(
                        width: baseSize.width * scale,
                        height: baseSize.height * scale
                    )
                    switch choice.0 {
                    case .below:
                        origin = NSPoint(
                            x: clamped(
                                avoided.midX - panelSize.width / 2,
                                from: safeFrame.minX,
                                to: safeFrame.maxX - panelSize.width
                            ),
                            y: avoided.minY - gap - panelSize.height
                        )
                    case .above:
                        origin = NSPoint(
                            x: clamped(
                                avoided.midX - panelSize.width / 2,
                                from: safeFrame.minX,
                                to: safeFrame.maxX - panelSize.width
                            ),
                            y: avoided.maxY + gap
                        )
                    case .right:
                        origin = NSPoint(
                            x: avoided.maxX + gap,
                            y: clamped(
                                avoided.midY - panelSize.height / 2,
                                from: safeFrame.minY,
                                to: safeFrame.maxY - panelSize.height
                            )
                        )
                    case .left:
                        origin = NSPoint(
                            x: avoided.minX - gap - panelSize.width,
                            y: clamped(
                                avoided.midY - panelSize.height / 2,
                                from: safeFrame.minY,
                                to: safeFrame.maxY - panelSize.height
                            )
                        )
                    }
                }
            }
        }

        setContentSize(panelSize)
        setFrameOrigin(origin)
    }

    private func clamped(_ value: CGFloat, from lower: CGFloat, to upper: CGFloat) -> CGFloat {
        min(max(value, lower), max(lower, upper))
    }
}

private final class NativeHandwritingView: NSView {
    private let visibleCandidateCount = 4
    private let candidateBarFraction: CGFloat = 75 / 450
    private let deleteWidthFraction: CGFloat = 89 / 622
    private var candidates: [String] = []
    private var candidateOffset = 0

    var strokes: [[CGPoint]] = [] {
        didSet { needsDisplay = true }
    }
    var highlightedCandidate: Int? {
        didSet { needsDisplay = true }
    }
    var deleteIsHighlighted = false {
        didSet { needsDisplay = true }
    }
    var isPaused = false {
        didSet {
            alphaValue = isPaused ? 0.94 : 1
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("手写输入")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCandidates(_ newCandidates: [String]) {
        candidates = newCandidates
        candidateOffset = 0
        highlightedCandidate = nil
        needsDisplay = true
    }

    func candidateIndex(atNormalizedX x: CGFloat) -> Int? {
        let clampedX = min(max(x, 0), 1)
        let candidateRegion = 1 - deleteWidthFraction
        guard clampedX < candidateRegion else { return nil }
        let slot = min(
            Int(clampedX / (candidateRegion / CGFloat(visibleCandidateCount))),
            visibleCandidateCount - 1
        )
        let index = candidateOffset + slot
        return candidates.indices.contains(index) ? index : nil
    }

    func isDelete(atNormalizedX x: CGFloat) -> Bool {
        x >= 1 - deleteWidthFraction
    }

    func scrollCandidates(by pageDelta: Int) {
        guard candidates.count > visibleCandidateCount else { return }
        let maximumOffset = max(0, candidates.count - visibleCandidateCount)
        let newOffset = min(
            maximumOffset,
            max(0, candidateOffset + pageDelta * visibleCandidateCount)
        )
        guard newOffset != candidateOffset else { return }
        candidateOffset = newOffset
        highlightedCandidate = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let outline = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
            xRadius: 10,
            yRadius: 10
        )
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()

        NSColor(
            calibratedRed: 0.935,
            green: 0.952,
            blue: 0.957,
            alpha: 0.985
        ).setFill()
        bounds.fill()

        drawCandidateBar()
        drawStrokes()

        NSGraphicsContext.restoreGraphicsState()
        NSColor(calibratedWhite: 0.66, alpha: 0.9).setStroke()
        outline.lineWidth = 1.5
        outline.stroke()
    }

    private func drawCandidateBar() {
        let barHeight = bounds.height * candidateBarFraction
        let barRect = NSRect(
            x: 0,
            y: bounds.maxY - barHeight,
            width: bounds.width,
            height: barHeight
        )
        NSColor(calibratedWhite: 1, alpha: 0.13).setFill()
        barRect.fill()

        let deleteWidth = bounds.width * deleteWidthFraction
        let candidateWidth = bounds.width - deleteWidth
        let slotWidth = candidateWidth / CGFloat(visibleCandidateCount)
        let separatorColor = NSColor(calibratedWhite: 0.77, alpha: 0.42)

        for slot in 1...visibleCandidateCount {
            let x = slotWidth * CGFloat(slot)
            let separator = NSBezierPath()
            separator.move(to: NSPoint(x: x, y: bounds.maxY - barHeight))
            separator.line(to: NSPoint(x: x, y: bounds.maxY))
            separator.lineWidth = 0.7
            separatorColor.setStroke()
            separator.stroke()
        }

        for slot in 0..<visibleCandidateCount {
            let index = candidateOffset + slot
            guard candidates.indices.contains(index) else { continue }
            let rect = NSRect(
                x: CGFloat(slot) * slotWidth,
                y: bounds.maxY - barHeight,
                width: slotWidth,
                height: barHeight
            )
            if highlightedCandidate == index {
                NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
                rect.fill()
            }
            drawCandidate(candidates[index], index: index, in: rect)
        }

        let deleteRect = NSRect(
            x: candidateWidth,
            y: bounds.maxY - barHeight,
            width: deleteWidth,
            height: barHeight
        )
        if deleteIsHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            deleteRect.fill()
        }
        drawDeleteSymbol(in: deleteRect)
    }

    private func drawCandidate(_ candidate: String, index: Int, in rect: NSRect) {
        let baseFontSize = max(20, min(34, rect.height * 0.45))
        var font = NSFont.systemFont(ofSize: baseFontSize, weight: .regular)
        let color = NSColor(
            calibratedRed: 0.18,
            green: 0.22,
            blue: 0.23,
            alpha: 1
        )
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        var string = NSAttributedString(string: candidate, attributes: attributes)
        let availableWidth = max(20, rect.width - 12)
        if string.size().width > availableWidth {
            let fittedSize = max(
                9,
                baseFontSize * availableWidth / string.size().width
            )
            font = NSFont.systemFont(ofSize: fittedSize, weight: .regular)
            attributes = [
                .font: font,
                .foregroundColor: color,
            ]
            string = NSAttributedString(string: candidate, attributes: attributes)
        }
        let size = string.size()
        string.draw(
            at: NSPoint(
                x: rect.midX - size.width / 2,
                y: rect.midY - size.height / 2 + 1
            )
        )
    }

    private func drawDeleteSymbol(in rect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: max(25, rect.height * 0.43),
            weight: .regular
        )
        guard let image = NSImage(
            systemSymbolName: "delete.left.fill",
            accessibilityDescription: "删除"
        )?.withSymbolConfiguration(configuration) else { return }
        let size = NSSize(
            width: min(44, rect.width * 0.56),
            height: min(31, rect.height * 0.43)
        )
        let imageRect = NSRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        image.draw(
            in: imageRect,
            from: .zero,
            operation: .sourceOver,
            fraction: deleteIsHighlighted ? 1 : 0.62
        )
    }

    private func drawStrokes() {
        NSColor(calibratedWhite: 0.28, alpha: 0.92).setStroke()
        let barHeight = bounds.height * candidateBarFraction
        let writingRect = NSRect(
            x: 10,
            y: 10,
            width: bounds.width - 20,
            height: bounds.height - barHeight - 17
        )

        for stroke in strokes {
            guard let first = stroke.first else { continue }
            let path = NSBezierPath()
            path.lineWidth = max(2.2, bounds.width / 178)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: previewPoint(first, in: writingRect))
            if stroke.count == 1 {
                let point = previewPoint(first, in: writingRect)
                path.line(to: NSPoint(x: point.x + 0.1, y: point.y + 0.1))
            } else {
                for point in stroke.dropFirst() {
                    path.line(to: previewPoint(point, in: writingRect))
                }
            }
            path.stroke()
        }
    }

    private func previewPoint(_ point: CGPoint, in rect: NSRect) -> NSPoint {
        NSPoint(
            x: rect.minX + point.x * rect.width,
            y: rect.minY + point.y * rect.height
        )
    }
}
