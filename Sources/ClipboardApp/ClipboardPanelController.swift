import AppKit
import ClipboardCore
import ClipboardDiagnostics
import Combine
import SwiftUI

@MainActor
final class PanelViewModel: ObservableObject {
    struct ScrollRequest: Equatable {
        enum Target: Equatable {
            case top
            case item(UUID)
        }

        let token: Int
        let target: Target
        let animated: Bool
    }

    enum ImagePreviewZoom: Equatable {
        case fit
        case scale(CGFloat)

        static let stops: [CGFloat] = [0.1, 0.2, 0.25, 0.33, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0]
        static let minScale: CGFloat = 0.1
        static let maxScale: CGFloat = 4.0

        var label: String {
            switch self {
            case .fit:
                return "适应窗口"
            case .scale(let value):
                return "\(Int((value * 100).rounded()))%"
            }
        }
    }

    @Published var activeTab: ClipboardTab = .history
    @Published var kindFilter: ClipboardKindFilter = .all
    @Published var searchQuery: String = ""
    @Published var selectedItemID: UUID?
    @Published var previewingItemID: UUID?
    @Published var previewZoom: ImagePreviewZoom = .fit
    var previewFitScale: CGFloat = 1.0
    @Published var renamingItem: ClipboardItem?
    @Published var renameDraft: String = ""
    @Published var focusSearchTrigger: Int = 0
    @Published private(set) var scrollRequest = ScrollRequest(token: 0, target: .top, animated: false)
    @Published var feedbackMessage: String?
    @Published var isPinned: Bool = false
    @Published var revealedItemID: UUID?
    @Published var isAccessibilityTrusted: Bool = DirectPasteService.isAccessibilityTrusted
    @Published var isAccessibilityBannerDismissed: Bool

    let store: ClipboardStore
    private var feedbackWorkItem: DispatchWorkItem?
    private static let accessibilityBannerDismissedKey = "clipboard.accessibilityBannerDismissed"

    init(store: ClipboardStore) {
        self.store = store
        self.isAccessibilityBannerDismissed = UserDefaults.standard.bool(forKey: Self.accessibilityBannerDismissedKey)
    }

    func refreshAccessibilityTrust() {
        let trusted = DirectPasteService.isAccessibilityTrusted
        isAccessibilityTrusted = trusted
        // 一旦获得授权，清除先前的“不再提示”标记，确保未来重签名/更新导致权限失效时能再次提醒。
        if trusted && isAccessibilityBannerDismissed {
            isAccessibilityBannerDismissed = false
            UserDefaults.standard.removeObject(forKey: Self.accessibilityBannerDismissedKey)
        }
    }

    func dismissAccessibilityBanner() {
        isAccessibilityBannerDismissed = true
        UserDefaults.standard.set(true, forKey: Self.accessibilityBannerDismissedKey)
    }

    func togglePinned() {
        isPinned.toggle()
        showFeedback(isPinned ? "已钉住窗口，复制后不自动关闭" : "已取消钉住")
    }

    func toggleRevealForSelected() {
        guard let item = selectedItem else { return }
        toggleReveal(item)
    }

    func toggleReveal(_ item: ClipboardItem) {
        if store.isPrivacyModeEnabled || SensitivePreview.looksSensitive(item) {
            if revealedItemID == item.id {
                revealedItemID = nil
            } else {
                revealedItemID = item.id
            }
        } else {
            if revealedItemID == item.id {
                revealedItemID = nil
            }
            store.toggleManuallyMasked(for: item)
        }
    }

    func isRevealed(_ item: ClipboardItem) -> Bool {
        revealedItemID == item.id
    }

    var filteredItems: [ClipboardItem] {
        store.items(for: activeTab, matching: searchQuery, kindFilter: kindFilter)
    }

    var kindCounts: [ClipboardKindFilter: Int] {
        store.kindCounts(for: activeTab, matching: searchQuery)
    }

    var selectedItem: ClipboardItem? {
        let items = filteredItems
        if let id = selectedItemID, let match = items.first(where: { $0.id == id }) {
            return match
        }
        return items.first
    }

    var previewableImageItems: [ClipboardItem] {
        filteredItems.filter { $0.kind == .image }
    }

    var previewingItem: ClipboardItem? {
        guard let id = previewingItemID else { return nil }
        return previewableImageItems.first { $0.id == id }
    }

    var previewingImageIndex: Int? {
        guard let id = previewingItemID else { return nil }
        return previewableImageItems.firstIndex { $0.id == id }
    }

    func clearImagePreview(restoreFocus: Bool = false) {
        let wasPreviewing = previewingItemID != nil
        previewingItemID = nil
        previewZoom = .fit
        previewFitScale = 1.0
        if restoreFocus && wasPreviewing {
            focusSearchTrigger &+= 1
        }
    }

    func selectKindFilter(_ filter: ClipboardKindFilter) {
        guard kindFilter != filter else { return }
        kindFilter = filter
        renamingItem = nil
        renameDraft = ""
        clearImagePreview()
        revealedItemID = nil
        setSelectedItemID(filteredItems.first?.id, scrollTarget: .top, animated: false)
    }

    func openImagePreview(_ item: ClipboardItem) {
        guard item.kind == .image else { return }
        renamingItem = nil
        renameDraft = ""
        selectItem(item.id)
        previewZoom = .fit
        previewFitScale = 1.0
        previewingItemID = item.id
    }

    func closeImagePreview() {
        clearImagePreview(restoreFocus: true)
    }

    @discardableResult
    func toggleImagePreviewForSelected() -> Bool {
        if previewingItem != nil {
            closeImagePreview()
            return true
        }
        guard let item = selectedItem, item.kind == .image else { return false }
        openImagePreview(item)
        return true
    }

    func stepImagePreview(delta: Int) {
        let images = previewableImageItems
        guard !images.isEmpty,
              let currentIndex = previewingImageIndex else { return }
        let nextIndex = min(max(currentIndex + delta, 0), images.count - 1)
        guard nextIndex != currentIndex else { return }
        let nextItem = images[nextIndex]
        previewZoom = .fit
        previewFitScale = 1.0
        previewingItemID = nextItem.id
        setSelectedItemID(nextItem.id, scrollTarget: .item(nextItem.id), animated: false)
    }

    private var effectivePreviewScale: CGFloat {
        switch previewZoom {
        case .fit:
            return previewFitScale
        case .scale(let current):
            return current
        }
    }

    func zoomInPreview() {
        let current = effectivePreviewScale
        if let next = ImagePreviewZoom.stops.first(where: { $0 > current + 0.01 }) {
            previewZoom = .scale(next)
        } else {
            previewZoom = .scale(ImagePreviewZoom.maxScale)
        }
    }

    func zoomOutPreview() {
        let current = effectivePreviewScale
        if let prev = ImagePreviewZoom.stops.last(where: { $0 < current - 0.01 }) {
            previewZoom = .scale(prev)
        } else {
            previewZoom = .scale(ImagePreviewZoom.minScale)
        }
    }

    func resetPreviewZoom() {
        previewZoom = .fit
    }

    func toggleActualSizePreview() {
        switch previewZoom {
        case .fit:
            previewZoom = .scale(1.0)
        case .scale:
            previewZoom = .fit
        }
    }

    func setActualSizePreview() {
        previewZoom = .scale(1.0)
    }

    private func setSelectedItemID(
        _ id: UUID?,
        scrollTarget: ScrollRequest.Target? = nil,
        animated: Bool = false
    ) {
        selectedItemID = id
        if revealedItemID != id {
            revealedItemID = nil
        }
        if let scrollTarget {
            scrollRequest = ScrollRequest(
                token: scrollRequest.token &+ 1,
                target: scrollTarget,
                animated: animated
            )
        }
    }

    func selectItem(_ id: UUID) {
        guard selectedItemID != id else { return }
        setSelectedItemID(id, scrollTarget: nil)
    }

    func resetForShow(tab: ClipboardTab) {
        activeTab = tab
        kindFilter = .all
        searchQuery = ""
        clearImagePreview()
        renamingItem = nil
        renameDraft = ""
        feedbackMessage = nil
        revealedItemID = nil
        // 重新打开面板时始终默认选中最新一条并回到顶部，避免停留在上次浏览的旧条目。
        setSelectedItemID(filteredItems.first?.id, scrollTarget: .top, animated: false)
        focusSearchTrigger &+= 1
    }

    func switchTab(_ tab: ClipboardTab) {
        guard activeTab != tab else { return }
        activeTab = tab
        clearImagePreview()
        renamingItem = nil
        renameDraft = ""
        revealedItemID = nil
        setSelectedItemID(filteredItems.first?.id, scrollTarget: .top, animated: false)
    }

    func syncSelection() {
        if previewingItemID != nil && previewingItem == nil {
            clearImagePreview(restoreFocus: true)
        }
        let items = filteredItems
        if let current = selectedItemID, items.contains(where: { $0.id == current }) {
            return
        }
        setSelectedItemID(items.first?.id, scrollTarget: items.isEmpty ? nil : .top, animated: false)
    }

    func moveSelection(delta: Int) {
        let items = filteredItems
        guard !items.isEmpty else {
            setSelectedItemID(nil)
            return
        }
        let nextID: UUID
        if let currentID = selectedItemID,
           let index = items.firstIndex(where: { $0.id == currentID }) {
            let nextIndex = min(max(index + delta, 0), items.count - 1)
            nextID = items[nextIndex].id
        } else if let fallback = delta >= 0 ? items.first : items.last {
            nextID = fallback.id
        } else {
            return
        }
        setSelectedItemID(nextID, scrollTarget: .item(nextID), animated: true)
    }

    func beginRename(_ item: ClipboardItem) {
        guard activeTab == .favorites else { return }
        renamingItem = item
        renameDraft = item.title ?? ""
    }

    func commitRename() {
        guard let item = renamingItem else { return }
        store.renameFavorite(id: item.id, title: renameDraft)
        renamingItem = nil
        renameDraft = ""
        focusSearchTrigger &+= 1
    }

    func cancelRename() {
        renamingItem = nil
        renameDraft = ""
        focusSearchTrigger &+= 1
    }

    func toggleFavoriteForSelected() {
        guard let item = selectedItem else { return }
        toggleFavorite(item)
    }

    func toggleFavorite(_ item: ClipboardItem) {
        if activeTab == .favorites {
            store.removeFavorite(id: item.id)
            showFeedback("已取消收藏")
        } else {
            let added = store.toggleFavorite(for: item)
            showFeedback(added ? "已加入收藏" : "已取消收藏")
        }
        syncSelection()
    }

    func deleteSelected() {
        guard let item = selectedItem else { return }
        delete(item)
    }

    func delete(_ item: ClipboardItem) {
        if activeTab == .history {
            store.deleteHistoryItem(id: item.id)
        } else {
            store.removeFavorite(id: item.id)
        }
        syncSelection()
    }

    func showFeedback(_ message: String) {
        feedbackWorkItem?.cancel()
        feedbackMessage = message
        let workItem = DispatchWorkItem { [weak self] in
            self?.feedbackMessage = nil
        }
        feedbackWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: workItem)
    }
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class ClipboardPanelController {
    private let store: ClipboardStore
    private let viewModel: PanelViewModel
    private let targetApplicationProvider: () -> NSRunningApplication?
    private let onOpenSettings: () -> Void
    private let onConfirmClearHistory: () -> Void

    private var panel: KeyablePanel?
    private var keyMonitor: Any?
    private var outsideClickMonitor: Any?
    private var lastShownAt: Date?
    private var hasPositionedOnce = false
    private var pinCancellable: AnyCancellable?
    private var pendingPasteTask: Task<Void, Never>?

    private static let frameAutosaveName = NSWindow.FrameAutosaveName("ClipboardHistoryPanelFrame")

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var isPinned: Bool {
        viewModel.isPinned
    }

    var shownDuration: TimeInterval {
        guard let lastShownAt else { return .greatestFiniteMagnitude }
        return Date().timeIntervalSince(lastShownAt)
    }

    init(
        store: ClipboardStore,
        targetApplicationProvider: @escaping () -> NSRunningApplication? = { nil },
        onOpenSettings: @escaping () -> Void,
        onConfirmClearHistory: @escaping () -> Void
    ) {
        self.store = store
        self.viewModel = PanelViewModel(store: store)
        self.targetApplicationProvider = targetApplicationProvider
        self.onOpenSettings = onOpenSettings
        self.onConfirmClearHistory = onConfirmClearHistory
        self.pinCancellable = viewModel.$isPinned
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pinned in
                self?.applySpaceBehavior(pinned: pinned)
            }
    }

    private func applySpaceBehavior(pinned: Bool) {
        // .canJoinAllSpaces 与 .moveToActiveSpace 互斥：
        // 钉住时加入所有桌面空间（可随切换桌面常驻），未钉住时呼出移动到当前活跃空间。
        panel?.collectionBehavior = pinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    func show(tab: ClipboardTab) {
        pendingPasteTask?.cancel()
        pendingPasteTask = nil

        let panel = ensurePanel()
        viewModel.refreshAccessibilityTrust()
        viewModel.resetForShow(tab: tab)
        if !hasPositionedOnce {
            positionPanelIfNeeded(panel)
            hasPositionedOnce = true
        } else {
            ensureFrameVisibleOnAnyScreen(panel)
        }
        lastShownAt = Date()

        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeMain()
        panel.orderFrontRegardless()
        installKeyMonitor()
        installOutsideClickMonitor()

        // 菜单栏菜单收起后的下一帧再补一次激活与搜索框聚焦，确保从菜单栏打开始终可直接输入和方向键操作。
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel.isVisible else { return }
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            self.viewModel.focusSearchTrigger &+= 1
        }
    }

    func hide(deactivateApp: Bool, cancelPendingPaste: Bool = true) {
        let wasVisible = isVisible
        if cancelPendingPaste && wasVisible {
            pendingPasteTask?.cancel()
            pendingPasteTask = nil
        }
        removeKeyMonitor()
        removeOutsideClickMonitor()
        viewModel.cancelRename()
        viewModel.clearImagePreview()
        viewModel.revealedItemID = nil
        panel?.orderOut(nil)
        if deactivateApp {
            NSApp.hide(nil)
        }
    }

    func copyAndClose(_ item: ClipboardItem) {
        guard store.copyToPasteboard(item) else {
            viewModel.showFeedback("复制失败")
            return
        }

        viewModel.refreshAccessibilityTrust()
        let targetApp = activeTargetApplication()
        let canAutoPaste = store.isAutoPasteEnabled
            && viewModel.isAccessibilityTrusted
            && targetApp != nil

        guard canAutoPaste, let targetApp else {
            if store.isAutoPasteEnabled && !viewModel.isAccessibilityTrusted {
                ClipboardDiagnostics.shared.record(.debug, module: "app", event: "auto_paste_skipped_no_permission")
            }
            if viewModel.isPinned {
                viewModel.showFeedback("已复制到剪贴板")
            } else {
                hide(deactivateApp: true)
            }
            return
        }

        if viewModel.isPinned {
            pasteIntoTargetWhilePinned(targetApp)
        } else {
            hide(deactivateApp: true)
            schedulePasteIntoTarget(targetApp, stayPinned: false)
        }
    }

    private func activeTargetApplication() -> NSRunningApplication? {
        guard let app = targetApplicationProvider(),
              !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        return app
    }

    private func pasteIntoTargetWhilePinned(_ targetApp: NSRunningApplication) {
        if store.isAutoPasteWithoutInputCheckEnabled {
            schedulePasteIntoTarget(targetApp, stayPinned: true)
            return
        }
        // 钉住模式下先静默探测焦点：若明确不在输入框内，不切走面板焦点。
        if let preflight = DirectPasteService.focusedElementSnapshot(for: targetApp),
           !preflight.isEditableTextInput {
            if DirectPasteService.enableAccessibilityTreeIfNeeded(for: targetApp) {
                pendingPasteTask?.cancel()
                pendingPasteTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(for: .milliseconds(45))
                    if Task.isCancelled { return }
                    guard !targetApp.isTerminated,
                          DirectPasteService.isFocusedElementEditableInput(in: targetApp) else {
                        self.viewModel.showFeedback("已复制到剪贴板")
                        ClipboardDiagnostics.shared.record(.debug, module: "app", event: "auto_paste_skipped_not_input")
                        return
                    }
                    self.schedulePasteIntoTarget(targetApp, stayPinned: true)
                }
                return
            }
            viewModel.showFeedback("已复制到剪贴板")
            ClipboardDiagnostics.shared.record(.debug, module: "app", event: "auto_paste_skipped_not_input")
            return
        }
        schedulePasteIntoTarget(targetApp, stayPinned: true)
    }

    private func schedulePasteIntoTarget(_ targetApp: NSRunningApplication, stayPinned: Bool) {
        pendingPasteTask?.cancel()
        let targetPID = targetApp.processIdentifier
        let skipInputCheck = store.isAutoPasteWithoutInputCheckEnabled
        let didPreActivateAX = !skipInputCheck && DirectPasteService.enableAccessibilityTreeIfNeeded(for: targetApp)
        NSApp.yieldActivation(to: targetApp)
        targetApp.activate()

        pendingPasteTask = Task { @MainActor [weak self] in
            guard let self else { return }

            @MainActor
            func showCopyFallbackIfPinned() {
                if !Task.isCancelled && stayPinned {
                    self.viewModel.showFeedback("已复制到剪贴板")
                }
            }

            @MainActor
            func performCommandV(feedback: String) {
                if DirectPasteService.postCommandV() {
                    ClipboardDiagnostics.shared.record(.info, module: "app", event: "auto_paste_triggered")
                    if stayPinned {
                        self.viewModel.showFeedback(feedback)
                    }
                } else {
                    showCopyFallbackIfPinned()
                }
            }

            // 等待目标应用回到前台（最长约 300ms），避免 ⌘V 发送过早丢失。
            for _ in 0..<15 {
                if Task.isCancelled { return }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
                    break
                }
                try? await Task.sleep(for: .milliseconds(20))
            }

            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { return }

            @MainActor
            func canContinuePaste() -> Bool {
                !targetApp.isTerminated
                    && NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
                    && (stayPinned || !self.isVisible)
            }

            guard canContinuePaste() else {
                showCopyFallbackIfPinned()
                return
            }

            if skipInputCheck {
                performCommandV(feedback: "已粘贴到当前应用")
                return
            }

            var snapshot = DirectPasteService.focusedElementSnapshot(for: targetApp)
            if snapshot?.isEditableTextInput != true {
                if didPreActivateAX || DirectPasteService.enableAccessibilityTreeIfNeeded(for: targetApp) {
                    try? await Task.sleep(for: .milliseconds(45))
                    if Task.isCancelled { return }
                    guard canContinuePaste() else {
                        showCopyFallbackIfPinned()
                        return
                    }
                    snapshot = DirectPasteService.focusedElementSnapshot(for: targetApp)
                }
            }

            if snapshot?.isEditableTextInput == true {
                performCommandV(feedback: "已粘贴到输入框")
                return
            }

            ClipboardLog.app.debug(
                "auto_paste_skipped_not_input bundle=\(targetApp.bundleIdentifier ?? "nil", privacy: .public) role=\(snapshot?.role ?? "nil", privacy: .public) subrole=\(snapshot?.subrole ?? "nil", privacy: .public) editable=\(String(describing: snapshot?.isEditable), privacy: .public) valSet=\(snapshot?.isValueSettable ?? false, privacy: .public) selSet=\(snapshot?.isSelectedTextSettable ?? false, privacy: .public) insPoint=\(snapshot?.hasInsertionPoint ?? false, privacy: .public) ancEditable=\(snapshot?.ancestorIsEditable ?? false, privacy: .public)"
            )
            ClipboardDiagnostics.shared.record(.debug, module: "app", event: "auto_paste_skipped_not_input")
            showCopyFallbackIfPinned()
        }
    }

    private func ensurePanel() -> KeyablePanel {
        if let existing = panel {
            return existing
        }

        let size = NSSize(width: 640, height: 488)
        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.canHide = true
        panel.level = .floating
        panel.minSize = NSSize(width: 480, height: 340)
        panel.maxSize = NSSize(width: 1100, height: 900)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = viewModel.isPinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.setFrameAutosaveName(Self.frameAutosaveName)

        let rootView = ClipboardPanelView(
            store: store,
            viewModel: viewModel,
            onCopyItem: { [weak self] item in self?.copyAndClose(item) },
            onClose: { [weak self] in self?.hide(deactivateApp: true) },
            onOpenSettings: onOpenSettings,
            onConfirmClearHistory: onConfirmClearHistory
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    private func positionPanelIfNeeded(_ panel: NSPanel) {
        if panel.setFrameUsingName(Self.frameAutosaveName) {
            ensureFrameVisibleOnAnyScreen(panel)
            return
        }
        positionPanelCentered(panel)
    }

    private func positionPanelCentered(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }

        let size = panel.frame.size
        let x = round(visibleFrame.midX - size.width / 2)
        let y = round(visibleFrame.minY + (visibleFrame.height - size.height) * 0.62)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func ensureFrameVisibleOnAnyScreen(_ panel: NSPanel) {
        let frame = panel.frame
        let isVisible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
        if !isVisible {
            positionPanelCentered(panel)
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible, !self.viewModel.isPinned else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.hide(deactivateApp: false)
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        // 中文/日文输入法正在组合候选项时，将回车、方向键与 Esc 完整交回输入法处理。
        if let inputClient = NSApp.keyWindow?.firstResponder as? NSTextInputClient,
           inputClient.hasMarkedText() {
            return event
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // 重命名输入中，只拦截 Esc 取消；其他编辑快捷键（⌘A/⌘C/⌘V/⌘X/⌘Z/回车等）交给输入框处理。
        if viewModel.renamingItem != nil {
            if event.keyCode == 53 { // Esc
                viewModel.cancelRename()
                return nil
            }
            return event
        }

        // Cmd + Shift 快捷键
        if flags == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "p" {
            store.togglePrivacyMode()
            viewModel.revealedItemID = nil
            viewModel.showFeedback(store.isPrivacyModeEnabled ? "已开启隐私模式（遮罩预览）" : "已关闭隐私模式")
            return nil
        }

        // 图片大图预览打开时的专用快捷键
        if let previewItem = viewModel.previewingItem {
            return handleImagePreviewKeyDown(event, flags: flags, item: previewItem)
        }

        // Cmd 快捷键（不拦截标准文本编辑快捷键 ⌘A / ⌘C / ⌘V / ⌘X / ⌘Z）
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "1":
                viewModel.switchTab(.history)
                return nil
            case "2":
                viewModel.switchTab(.favorites)
                return nil
            case "d":
                viewModel.toggleFavoriteForSelected()
                return nil
            case "e":
                viewModel.toggleRevealForSelected()
                return nil
            case "p":
                viewModel.togglePinned()
                return nil
            case "y":
                if viewModel.toggleImagePreviewForSelected() {
                    return nil
                }
            case ",":
                onOpenSettings()
                return nil
            default:
                break
            }
            // 搜索框有文字时，⌘⌫ 保留给输入框清空当前行；搜索框为空时用于删除选中条目。
            if event.keyCode == 51, viewModel.searchQuery.isEmpty { // Cmd + Delete
                viewModel.deleteSelected()
                return nil
            }
        }

        // 无修饰键导航（macOS 方向键会同时携带 .numericPad 与 .function 标志位）
        let navigationModifiers = flags.subtracting([.numericPad, .function])
        if navigationModifiers.isEmpty {
            switch event.keyCode {
            case 49: // Space: 搜索框为空且当前选中图片时快速预览大图
                if viewModel.searchQuery.isEmpty, viewModel.toggleImagePreviewForSelected() {
                    return nil
                }
            case 125: // Down Arrow
                viewModel.moveSelection(delta: 1)
                return nil
            case 126: // Up Arrow
                viewModel.moveSelection(delta: -1)
                return nil
            case 36, 76: // Return / Keypad Enter
                if let item = viewModel.selectedItem {
                    copyAndClose(item)
                    return nil
                }
            case 53: // Esc
                hide(deactivateApp: true)
                return nil
            default:
                break
            }
        }

        return event
    }

    private func handlePreviewZoomKey(_ chars: String?) -> Bool {
        switch chars {
        case "=", "+":
            viewModel.zoomInPreview()
            return true
        case "-":
            viewModel.zoomOutPreview()
            return true
        case "0":
            viewModel.resetPreviewZoom()
            return true
        case "1":
            viewModel.setActualSizePreview()
            return true
        default:
            return false
        }
    }

    private func handleImagePreviewKeyDown(
        _ event: NSEvent,
        flags: NSEvent.ModifierFlags,
        item: ClipboardItem
    ) -> NSEvent? {
        let chars = event.charactersIgnoringModifiers?.lowercased()
        let baseFlags = flags.subtracting([.numericPad, .function])

        if baseFlags == [.command, .shift], chars == "+" || chars == "=" {
            viewModel.zoomInPreview()
            return nil
        }

        if baseFlags == .command {
            if handlePreviewZoomKey(chars) {
                return nil
            }
            switch chars {
            case "y":
                viewModel.closeImagePreview()
                return nil
            case "d":
                viewModel.toggleFavorite(item)
                return nil
            case "e":
                viewModel.toggleReveal(item)
                return nil
            case "p":
                viewModel.togglePinned()
                return nil
            case ",":
                onOpenSettings()
                return nil
            default:
                break
            }
            if event.keyCode == 51 { // Cmd + Delete
                viewModel.delete(item)
                return nil
            }
            return event
        }

        if (baseFlags.isEmpty || baseFlags == .shift), handlePreviewZoomKey(chars) {
            return nil
        }

        if baseFlags.isEmpty {
            switch event.keyCode {
            case 53, 49: // Esc / Space
                viewModel.closeImagePreview()
                return nil
            case 123, 126: // Left / Up
                viewModel.stepImagePreview(delta: -1)
                return nil
            case 124, 125: // Right / Down
                viewModel.stepImagePreview(delta: 1)
                return nil
            case 36, 76: // Return / Keypad Enter
                copyAndClose(item)
                return nil
            default:
                // 预览层打开时吞掉普通按键，避免误输入到后方隐藏的搜索框。
                return nil
            }
        }

        return event
    }
}
