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

    /// 采用 GPU / 自研框架自绘界面、默认不向 macOS 暴露内部输入框 AX 树的应用。
    public static let knownCustomRenderedInputBundleIdentifiers: Set<String> = [
        "com.tencent.xinWeChat",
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

    public static func isKnownCustomRenderedInputBundleIdentifier(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return knownCustomRenderedInputBundleIdentifiers.contains(bundleID)
    }

    public static func supportsContainerFallbackPaste(for bundleID: String?) -> Bool {
        isKnownTerminalBundleIdentifier(bundleID) || isKnownCustomRenderedInputBundleIdentifier(bundleID)
    }

    public static let ancestorFallbackRoles: Set<String> = [
        kAXStaticTextRole,
        kAXGroupRole,
        "AXWebArea",
    ]

    public static let containerFallbackRoles: Set<String> = [
        kAXGroupRole,
        kAXScrollAreaRole,
        kAXWindowRole,
    ]

    public static func isStandardTextInputRole(role: String?, subrole: String?) -> Bool {
        (role.map { textInputRoles.contains($0) } ?? false)
            || (subrole.map { textInputSubroles.contains($0) } ?? false)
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

        let isFallbackApp = Self.supportsContainerFallbackPaste(for: applicationBundleIdentifier)
        let isStandardTextRole = Self.isStandardTextInputRole(role: role, subrole: subrole)

        if isStandardTextRole {
            if isValueSettable || isSelectedTextSettable || hasInsertionPoint {
                return true
            }
            if isFallbackApp {
                return true
            }
            return false
        }

        if isSelectedTextSettable {
            return true
        }

        if let role, Self.ancestorFallbackRoles.contains(role), ancestorIsEditable {
            return true
        }

        if isValueSettable && hasInsertionPoint {
            return true
        }

        // 部分 GPU 渲染终端及自绘客户端（如微信 4.x）仅暴露 AXGroup / AXScrollArea / AXWindow，不提供标准文本属性。
        if isFallbackApp {
            if role == nil || role.map({ Self.containerFallbackRoles.contains($0) }) == true {
                return true
            }
        }

        return false
    }
}

/// 负责检测目标应用焦点是否位于输入框内，并在已授权辅助功能时模拟 ⌘V 直接粘贴。
public enum DirectPasteService {
    private static let editableAttribute = "AXEditable"
    private static let editableAncestorAttribute = "AXEditableAncestor"
    private static let manualAccessibilityAttribute = "AXManualAccessibility"
    private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"
    private static let messagingTimeoutSeconds: Float = 0.2
    private static let containerRolesRequiringActivation: Set<String> = [
        kAXWindowRole,
        kAXApplicationRole,
        kAXGroupRole,
        kAXScrollAreaRole,
        "AXWebArea",
    ]
    private struct ActivatedProcessKey: Hashable {
        let pid: pid_t
        let launchTimestamp: TimeInterval?
    }

    private static let activatedProcessesLock = NSLock()
    private static var activatedProcesses: Set<ActivatedProcessKey> = []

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

    /// 对 Electron / Chromium / Qt 等默认惰性构建无障碍树的应用按需激活 AX 树。
    /// 仅在首次对目标进程发起激活且至少一个属性设置成功时返回 true，避免重复触发与额外等待。
    @discardableResult
    public static func enableAccessibilityTreeIfNeeded(for application: NSRunningApplication) -> Bool {
        guard isAccessibilityTrusted, !application.isTerminated else {
            return false
        }

        if FocusedElementSnapshot.supportsContainerFallbackPaste(for: application.bundleIdentifier) {
            return false
        }

        let pid = application.processIdentifier
        let processKey = ActivatedProcessKey(
            pid: pid,
            launchTimestamp: application.launchDate?.timeIntervalSinceReferenceDate
        )
        activatedProcessesLock.lock()
        let alreadyActivated = activatedProcesses.contains(processKey)
        activatedProcessesLock.unlock()
        if alreadyActivated {
            return false
        }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeoutSeconds)

        let appElement = AXUIElementCreateApplication(pid)
        if let focused = copyElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute) {
            let role = copyStringAttribute(focused, attribute: kAXRoleAttribute)
            if let role, !containerRolesRequiringActivation.contains(role) {
                return false
            }
        }

        let manualAlreadyOn = copyBoolAttribute(appElement, attribute: manualAccessibilityAttribute) == true
        let enhancedAlreadyOn = copyBoolAttribute(appElement, attribute: enhancedUserInterfaceAttribute) == true

        var activated = false
        if !manualAlreadyOn,
           AXUIElementSetAttributeValue(appElement, manualAccessibilityAttribute as CFString, kCFBooleanTrue) == .success {
            activated = true
        }
        if !enhancedAlreadyOn,
           AXUIElementSetAttributeValue(appElement, enhancedUserInterfaceAttribute as CFString, kCFBooleanTrue) == .success {
            activated = true
        }

        if activated || manualAlreadyOn || enhancedAlreadyOn {
            activatedProcessesLock.lock()
            if activatedProcesses.count > 128 {
                activatedProcesses.removeAll(keepingCapacity: true)
            }
            activatedProcesses.insert(processKey)
            activatedProcessesLock.unlock()
        }
        return activated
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
            if FocusedElementSnapshot.supportsContainerFallbackPaste(for: application.bundleIdentifier) {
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
        if let editableAncestor = copyElementAttribute(element, attribute: editableAncestorAttribute),
           copyBoolAttribute(editableAncestor, attribute: editableAttribute) != false,
           copyBoolAttribute(editableAncestor, attribute: kAXEnabledAttribute) != false {
            ancestorIsEditable = true
        }

        if isEditable == nil,
           !ancestorIsEditable,
           let role,
           FocusedElementSnapshot.ancestorFallbackRoles.contains(role) {
            var parent = copyElementAttribute(element, attribute: kAXParentAttribute)
            for _ in 0..<4 {
                guard let currentParent = parent else { break }
                let parentEditable = copyBoolAttribute(currentParent, attribute: editableAttribute)
                let parentEnabled = copyBoolAttribute(currentParent, attribute: kAXEnabledAttribute)
                if parentEditable == false || parentEnabled == false {
                    break
                }
                if parentEditable == true {
                    ancestorIsEditable = true
                    break
                }
                let parentRole = copyStringAttribute(currentParent, attribute: kAXRoleAttribute)
                let parentSubrole = copyStringAttribute(currentParent, attribute: kAXSubroleAttribute)
                if FocusedElementSnapshot.isStandardTextInputRole(role: parentRole, subrole: parentSubrole),
                   (isAttributeSettable(currentParent, attribute: kAXValueAttribute)
                    || isAttributeSettable(currentParent, attribute: kAXSelectedTextAttribute)
                    || hasAttribute(currentParent, attribute: kAXInsertionPointLineNumberAttribute)) {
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
