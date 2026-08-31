import AppKit
import ApplicationServices

final class FocusedTextTarget {
    private var element: AXUIElement?
    private var ownerPID: pid_t = 0

    func clear() {
        element = nil
        ownerPID = 0
    }

    @discardableResult
    func captureFocusedTextControl(expectedOwnerPID: pid_t? = nil) -> Bool {
        // Never retain a target from a previous handwriting session when a
        // fresh AX lookup fails. Keep only the current frontmost PID so the
        // keyboard-event fallback cannot be routed to a stale application.
        element = nil
        ownerPID = expectedOwnerPID ?? 0

        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            system,
            kAXFocusedUIElementAttribute as CFString,
            &value
        ) == .success,
        let value,
        CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return false
        }

        let candidate = unsafeBitCast(value, to: AXUIElement.self)
        var candidatePID: pid_t = 0
        guard AXUIElementGetPid(candidate, &candidatePID) == .success,
              candidatePID != 0,
              expectedOwnerPID == nil || candidatePID == expectedOwnerPID
        else {
            return false
        }

        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(
            candidate,
            kAXRoleAttribute as CFString,
            &roleValue
        )
        let role = roleValue as? String
        let editableRoles = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            "AXSearchField",
            "AXWebArea",
        ]

        var selectedTextIsSettable = DarwinBoolean(false)
        let supportsSelectedText =
            AXUIElementIsAttributeSettable(
                candidate,
                kAXSelectedTextAttribute as CFString,
                &selectedTextIsSettable
            ) == .success && selectedTextIsSettable.boolValue

        guard role.map(editableRoles.contains) == true || supportsSelectedText else {
            return false
        }
        element = candidate
        ownerPID = candidatePID
        return true
    }

    func insert(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }

        if let element {
            var settable = DarwinBoolean(false)
            let attribute = kAXSelectedTextAttribute as CFString
            if AXUIElementIsAttributeSettable(element, attribute, &settable) == .success,
               settable.boolValue,
               AXUIElementSetAttributeValue(element, attribute, text as CFTypeRef) == .success {
                return true
            }
        }

        return postUnicodeKeyboardEvents(text)
    }

    func deleteBackward() -> Bool {
        postKeyEvent(keyCode: 51)
    }

    func insertSpace() -> Bool {
        postKeyEvent(keyCode: 49)
    }

    func insertNewline() -> Bool {
        postKeyEvent(keyCode: 36)
    }

    func caretScreenPoint() -> CGPoint? {
        guard let element else { return nil }

        var rangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeValue
        ) == .success,
        let rangeValue,
        CFGetTypeID(rangeValue) == AXValueGetTypeID() {
            var range = CFRange()
            let axRange = unsafeBitCast(rangeValue, to: AXValue.self)
            if AXValueGetValue(axRange, .cfRange, &range),
               let parameter = AXValueCreate(.cfRange, &range) {
                var boundsValue: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    element,
                    kAXBoundsForRangeParameterizedAttribute as CFString,
                    parameter,
                    &boundsValue
                ) == .success,
                let boundsValue,
                CFGetTypeID(boundsValue) == AXValueGetTypeID() {
                    var caretBounds = CGRect.zero
                    let axBounds = unsafeBitCast(boundsValue, to: AXValue.self)
                    if AXValueGetValue(axBounds, .cgRect, &caretBounds),
                       !caretBounds.isNull,
                       caretBounds.height > 0,
                       caretBounds.origin.x.isFinite,
                       caretBounds.origin.y.isFinite {
                        let point = CGPoint(
                            x: caretBounds.midX,
                            y: caretBounds.midY
                        )
                        if isPointOnDisplay(point) {
                            return point
                        }
                    }
                }
            }
        }

        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXPositionAttribute as CFString,
            &positionValue
        ) == .success,
        AXUIElementCopyAttributeValue(
            element,
            kAXSizeAttribute as CFString,
            &sizeValue
        ) == .success,
        let positionValue,
        let sizeValue,
        CFGetTypeID(positionValue) == AXValueGetTypeID(),
        CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(
            unsafeBitCast(positionValue, to: AXValue.self),
            .cgPoint,
            &position
        ),
        AXValueGetValue(
            unsafeBitCast(sizeValue, to: AXValue.self),
            .cgSize,
            &size
        ) else {
            return nil
        }
        let point = CGPoint(
            x: position.x + min(max(size.width / 2, 8), 24),
            y: position.y + size.height / 2
        )
        return isPointOnDisplay(point) ? point : nil
    }

    private func isPointOnDisplay(_ point: CGPoint) -> Bool {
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

    func focusedControlAppKitRect() -> NSRect? {
        guard let element,
              let quartzRect = elementQuartzRect(element),
              let desktopTop = NSScreen.screens.first?.frame.maxY else {
            return nil
        }
        return NSRect(
            x: quartzRect.minX,
            y: desktopTop - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    func caretAppKitPoint() -> CGPoint? {
        guard let point = caretScreenPoint(),
              let desktopTop = NSScreen.screens.first?.frame.maxY else {
            return nil
        }
        return CGPoint(x: point.x, y: desktopTop - point.y)
    }

    private func elementQuartzRect(_ target: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            target,
            kAXPositionAttribute as CFString,
            &positionValue
        ) == .success,
        AXUIElementCopyAttributeValue(
            target,
            kAXSizeAttribute as CFString,
            &sizeValue
        ) == .success,
        let positionValue,
        let sizeValue,
        CFGetTypeID(positionValue) == AXValueGetTypeID(),
        CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(
            unsafeBitCast(positionValue, to: AXValue.self),
            .cgPoint,
            &position
        ),
        AXValueGetValue(
            unsafeBitCast(sizeValue, to: AXValue.self),
            .cgSize,
            &size
        ),
        position.x.isFinite,
        position.y.isFinite,
        size.width > 0,
        size.height > 0 else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    private func postUnicodeKeyboardEvents(_ text: String) -> Bool {
        if ownerPID != 0,
           let app = NSRunningApplication(processIdentifier: ownerPID),
           !app.isActive {
            app.activate(options: [])
        }

        let units = Array(text.utf16)
        guard !units.isEmpty else { return false }
        let chunkSize = 20

        for start in stride(from: 0, to: units.count, by: chunkSize) {
            let end = min(start + chunkSize, units.count)
            let chunk = Array(units[start..<end])
            guard let down = CGEvent(
                keyboardEventSource: nil,
                virtualKey: 0,
                keyDown: true
            ),
            let up = CGEvent(
                keyboardEventSource: nil,
                virtualKey: 0,
                keyDown: false
            ) else { return false }

            down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }

    private func postKeyEvent(keyCode: CGKeyCode) -> Bool {
        guard let down = CGEvent(
            keyboardEventSource: nil,
            virtualKey: keyCode,
            keyDown: true
        ),
        let up = CGEvent(
            keyboardEventSource: nil,
            virtualKey: keyCode,
            keyDown: false
        ) else { return false }

        if ownerPID != 0 {
            down.postToPid(ownerPID)
            up.postToPid(ownerPID)
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }
}
