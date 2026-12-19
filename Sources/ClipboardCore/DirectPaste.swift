import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// 目标应用当前焦点元素的可编辑性快照，便于纯逻辑单元测试。
public struct FocusedElementSnapshot: Equatable, Sendable {
    public static let textInputRoles: Set<String> = [
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole,
        "AXSearchField",
    ]

    public static let textInputSubroles: Set<String> = [
        "AXSearchField",
        "AXSecureTextField",
    ]

    public static let knownTerminalBundleIdentifiers: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp-Preview",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "org.tabby",
    ]

    public let role: String?
    public let subrole: String?
    public let isEditable: Bool?
    public let isEnabled: Bool?
    public let isValueSettable: Bool
    public let isSelectedTextSettable: Bool
    public let hasInsertionPoint: Bool
    public let ancestorIsEditable: Bool
    public let applicationBundleIdentifier: String?

    public init(
        role: String? = nil,
        subrole: String? = nil,
        isEditable: Bool? = nil,
        isEnabled: Bool? = nil,
        isValueSettable: Bool = false,
        isSelectedTextSettable: Bool = false,
        hasInsertionPoint: Bool = false,
        ancestorIsEditable: Bool = false,
        applicationBundleIdentifier: String? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.isEditable = isEditable
        self.isEnabled = isEnabled
        self.isValueSettable = isValueSettable
        self.isSelectedTextSettable = isSelectedTextSettable
        self.hasInsertionPoint = hasInsertionPoint
        self.ancestorIsEditable = ancestorIsEditable
        self.applicationBundleIdentifier = applicationBundleIdentifier
    }

    public static func isKnownTerminalBundleIdentifier(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return knownTerminalBundleIdentifiers.contains(bundleID)
    }

    /// 判断当前焦点是否处于可接受文本/内容粘贴的输入框中。
    public var isEditableTextInput: Bool {
        if isEnabled == false {
            return false
        }
        if isEditable == true {
            return true
        }
        if isEditable == false {
            return false
        }

        let isTerminal = Self.isKnownTerminalBundleIdentifier(applicationBundleIdentifier)
        let isStandardTextRole = (role.map { Self.textInputRoles.contains($0) } ?? false)
            || (subrole.map { Self.textInputSubroles.contains($0) } ?? false)

        if isStandardTextRole {
            if isValueSettable || isSelectedTextSettable || hasInsertionPoint {
                return true
            }
            if isTerminal {
                return true
            }
            return false
        }

        if isSelectedTextSettable {
            return true
        }

        if (role == "AXStaticText" || role == "AXGroup") && ancestorIsEditable {
            return true
        }

        if isValueSettable && hasInsertionPoint {
            return true
        }

        // 部分 GPU 渲染终端仅暴露 AXGroup / AXScrollArea / AXWindow，不提供标准文本属性。
        if isTerminal {
            if role == nil || role == "AXGroup" || role == "AXScrollArea" || role == "AXWindow" {
                return true
            }
        }

        return false
    }
}

/// 负责检测目标应用焦点是否位于输入框内，并在已授权辅助功能时模拟 ⌘V 直接粘贴。
public enum DirectPasteService {
    private static let editableAttribute = "AXEditable"
    private static let messagingTimeoutSeconds: Float = 0.2

    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPermission() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func focusedElementSnapshot(for application: NSRunningApplication) -> FocusedElementSnapshot? {
        guard isAccessibilityTrusted, !application.isTerminated else {
            return nil
        }

        // 对 system-wide AXUIElement 设置进程级默认超时，覆盖后续所有 AXUIElement 查询，避免目标应用卡死拖垮主线程。
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeoutSeconds)

        let pid = application.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)

        var focused = copyElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute)
        if focused == nil {
            if let candidate = copyElementAttribute(systemWide, attribute: kAXFocusedUIElementAttribute) {
                var candidatePID: pid_t = 0
                if AXUIElementGetPid(candidate, &candidatePID) == .success, candidatePID == pid {
                    focused = candidate
                }
            }
        }

        guard let element = focused else {
            if FocusedElementSnapshot.isKnownTerminalBundleIdentifier(application.bundleIdentifier) {
                return FocusedElementSnapshot(applicationBundleIdentifier: application.bundleIdentifier)
            }
            return nil
        }

        let role = copyStringAttribute(element, attribute: kAXRoleAttribute)
        let subrole = copyStringAttribute(element, attribute: kAXSubroleAttribute)
        let isEditable = copyBoolAttribute(element, attribute: editableAttribute)
        let isEnabled = copyBoolAttribute(element, attribute: kAXEnabledAttribute)
        let isValueSettable = isAttributeSettable(element, attribute: kAXValueAttribute)
        let isSelectedTextSettable = isAttributeSettable(element, attribute: kAXSelectedTextAttribute)
        let hasInsertionPoint = hasAttribute(element, attribute: kAXInsertionPointLineNumberAttribute)

        var ancestorIsEditable = false
        if isEditable == nil && (role == "AXStaticText" || role == "AXGroup") {
            var parent = copyElementAttribute(element, attribute: kAXParentAttribute)
            for _ in 0..<2 {
                guard let currentParent = parent else { break }
                if copyBoolAttribute(currentParent, attribute: editableAttribute) == true {
                    ancestorIsEditable = true
                    break
                }
                parent = copyElementAttribute(currentParent, attribute: kAXParentAttribute)
            }
        }

        return FocusedElementSnapshot(
            role: role,
            subrole: subrole,
            isEditable: isEditable,
            isEnabled: isEnabled,
            isValueSettable: isValueSettable,
            isSelectedTextSettable: isSelectedTextSettable,
            hasInsertionPoint: hasInsertionPoint,
            ancestorIsEditable: ancestorIsEditable,
            applicationBundleIdentifier: application.bundleIdentifier
        )
    }

    public static func isFocusedElementEditableInput(in application: NSRunningApplication) -> Bool {
        focusedElementSnapshot(for: application)?.isEditableTextInput ?? false
    }

    /// 向当前活跃应用发送一次 ⌘V 粘贴按键事件。
    @discardableResult
    public static func postCommandV() -> Bool {
        guard isAccessibilityTrusted,
              let source = CGEventSource(stateID: .privateState) else {
            return false
        }

        let vKeyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Accessibility Helpers

    private static func copyElementAttribute(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value as? String
    }

    private static func copyBoolAttribute(_ element: AXUIElement, attribute: String) -> Bool? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    private static func hasAttribute(_ element: AXUIElement, attribute: String) -> Bool {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return error == .success && value != nil
    }

    private static func isAttributeSettable(_ element: AXUIElement, attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return error == .success && settable.boolValue
    }
}
