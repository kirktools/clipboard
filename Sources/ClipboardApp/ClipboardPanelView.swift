import AppKit
import ClipboardCore
import SwiftUI

struct ClipboardPanelView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var viewModel: PanelViewModel

    let onCopyItem: (ClipboardItem) -> Void
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    let onConfirmClearHistory: () -> Void

    @FocusState private var isSearchFocused: Bool
    @FocusState private var isRenameFocused: Bool
    @State private var hoveredItemID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            windowTitleBar
            Divider()
            ZStack {
                VStack(spacing: 0) {
                    headerBar
                    Divider()
                    categoryFilterBar
                    Divider()
                    statusBanner
                    renameBar
                    itemList
                    Divider()
                    footerBar
                }

                if let previewItem = viewModel.previewingItem {
                    ImagePreviewOverlay(
                        item: previewItem,
                        image: store.image(for: previewItem),
                        imageIndex: viewModel.previewingImageIndex ?? 0,
                        totalImages: viewModel.previewableImageItems.count,
                        isFavorited: viewModel.activeTab == .favorites || store.isFavorited(previewItem),
                        privacyMode: store.isPrivacyModeEnabled,
                        isRevealed: viewModel.isRevealed(previewItem),
                        isAutoPasteEnabled: store.isAutoPasteEnabled,
                        feedbackMessage: viewModel.feedbackMessage,
                        zoom: viewModel.previewZoom,
                        onFitScaleChange: { scale in
                            viewModel.previewFitScale = scale
                        },
                        onClose: {
                            viewModel.closeImagePreview()
                        },
                        onPrevious: {
                            viewModel.stepImagePreview(delta: -1)
                        },
                        onNext: {
                            viewModel.stepImagePreview(delta: 1)
                        },
                        onZoomIn: {
                            viewModel.zoomInPreview()
                        },
                        onZoomOut: {
                            viewModel.zoomOutPreview()
                        },
                        onToggleActualSize: {
                            viewModel.toggleActualSizePreview()
                        },
                        onToggleReveal: {
                            viewModel.toggleReveal(previewItem)
                        },
                        onToggleFavorite: {
                            viewModel.toggleFavorite(previewItem)
                        },
                        onCopy: {
                            onCopyItem(previewItem)
                        }
                    )
                    .transition(.opacity)
                }
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 340, maxHeight: .infinity)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .onChange(of: viewModel.focusSearchTrigger) { _, _ in
            DispatchQueue.main.async {
                if viewModel.previewingItemID == nil {
                    isSearchFocused = true
                }
            }
        }
        .onChange(of: viewModel.previewingItemID) { _, newValue in
            if newValue != nil {
                isSearchFocused = false
            }
        }
        .onChange(of: viewModel.searchQuery) { _, _ in
            viewModel.syncSelection()
        }
        .onChange(of: store.history) { _, _ in
            viewModel.syncSelection()
        }
        .onChange(of: store.favorites) { _, _ in
            viewModel.syncSelection()
        }
        .onChange(of: viewModel.renamingItem) { _, newValue in
            if newValue != nil {
                DispatchQueue.main.async {
                    isRenameFocused = true
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshAccessibilityTrust()
        }
    }

    // MARK: - Window Drag & Pin Bar

    private var windowTitleBar: some View {
        ZStack {
            WindowDragArea()

            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true ? "Clipboard Dev" : "Clipboard")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                if viewModel.isPinned {
                    Text("已钉住")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.16))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                if store.isPrivacyModeEnabled {
                    Text("隐私模式")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.18))
                        .foregroundStyle(Color.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }

                Spacer()

                Button {
                    store.togglePrivacyMode()
                    viewModel.revealedItemID = nil
                } label: {
                    Image(systemName: store.isPrivacyModeEnabled ? "eye.slash.fill" : "eye")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(store.isPrivacyModeEnabled ? Color.orange : Color.secondary)
                        .frame(width: 22, height: 22)
                        .background(store.isPrivacyModeEnabled ? Color.orange.opacity(0.16) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(store.isPrivacyModeEnabled ? "关闭隐私模式 (⌘⇧P)" : "开启隐私模式，遮罩全部预览 (⌘⇧P)")

                Button {
                    viewModel.togglePinned()
                } label: {
                    Image(systemName: viewModel.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(viewModel.isPinned ? Color.accentColor : Color.secondary)
                        .frame(width: 22, height: 22)
                        .background(viewModel.isPinned ? Color.accentColor.opacity(0.14) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(viewModel.isPinned ? "取消钉住窗口 (⌘P)" : "钉住窗口，方便连续复制 (⌘P)")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("关闭窗口 (Esc)")
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 30)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 14, weight: .medium))

                TextField(
                    viewModel.activeTab == .history ? "搜索最近剪贴板文本、链接…" : "搜索收藏名称、文本、链接…",
                    text: $viewModel.searchQuery
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($isSearchFocused)

                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            tabSwitcher
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var categoryFilterBar: some View {
        let counts = viewModel.kindCounts
        return HStack(spacing: 6) {
            ForEach(ClipboardKindFilter.allCases, id: \.self) { filter in
                categoryFilterButton(filter: filter, count: counts[filter] ?? 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func categoryFilterButton(filter: ClipboardKindFilter, count: Int) -> some View {
        let isSelected = viewModel.kindFilter == filter
        return Button {
            viewModel.selectKindFilter(filter)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: iconName(for: filter))
                    .font(.system(size: 10.5, weight: .medium))
                Text(filter.title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                Text("\(count)")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                isSelected
                    ? Color.accentColor.opacity(0.15)
                    : Color.primary.opacity(0.05)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconName(for filter: ClipboardKindFilter) -> String {
        switch filter {
        case .all: "square.grid.2x2"
        case .text: "doc.text"
        case .link: "link"
        case .image: "photo"
        }
    }

    private var tabSwitcher: some View {
        HStack(spacing: 4) {
            tabButton(tab: .history, count: store.history.count)
            tabButton(tab: .favorites, count: store.favorites.count)
        }
        .padding(3)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func tabButton(tab: ClipboardTab, count: Int) -> some View {
        let isSelected = viewModel.activeTab == tab
        return Button {
            viewModel.switchTab(tab)
        } label: {
            HStack(spacing: 4) {
                Text(tab.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                Text("\(count)")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 1, y: 1)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Banners

    @ViewBuilder
    private var statusBanner: some View {
        if store.accessState == .alwaysDeny {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("系统已拒绝剪贴板读取，请在系统设置中允许 Clipboard 访问剪贴板。")
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer()
                Button("前往设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.12))
            Divider()
        } else if store.isRecordingPaused {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.secondary)
                Text("已暂停记录剪贴板，新复制的内容不会被保存。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复记录") {
                    store.setRecordingPaused(false)
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.04))
            Divider()
        } else if store.isPrivacyModeEnabled {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash.fill")
                    .foregroundStyle(.orange)
                Text("隐私模式已开启：列表预览与图片缩略图已遮罩，按 ⌘E 可临时查看当前项。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("关闭") {
                    store.setPrivacyModeEnabled(false)
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.08))
            Divider()
        }

        if store.isAutoPasteEnabled && !viewModel.isAccessibilityTrusted && !viewModel.isAccessibilityBannerDismissed {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.circle.fill")
                    .foregroundStyle(.orange)
                Text("需要「辅助功能」权限，才能检测光标输入框并自动 ⌘V 粘贴（未授权时仅复制）。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("前往授权") {
                    viewModel.isAccessibilityTrusted = DirectPasteService.requestAccessibilityPermission()
                    if !viewModel.isAccessibilityTrusted {
                        DirectPasteService.openAccessibilitySettings()
                    }
                }
                .controlSize(.small)
                Button {
                    viewModel.dismissAccessibilityBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("关闭提示（可在设置中随时授权）")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.08))
            Divider()
        }
    }

    @ViewBuilder
    private var renameBar: some View {
        if viewModel.renamingItem != nil {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .foregroundStyle(.secondary)
                TextField("输入收藏名称（留空恢复默认）", text: $viewModel.renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .focused($isRenameFocused)
                    .onSubmit {
                        viewModel.commitRename()
                    }
                Button("保存") {
                    viewModel.commitRename()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("取消") {
                    viewModel.cancelRename()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.08))
            Divider()
        }
    }

    // MARK: - List

    private static let listTopAnchorID = "clipboard-list-top-anchor"

    private var itemList: some View {
        let items = viewModel.filteredItems
        return Group {
            if items.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            Color.clear
                                .frame(height: 4)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                                .id(Self.listTopAnchorID)

                            ForEach(items) { item in
                                ClipboardItemRow(
                                    item: item,
                                    tab: viewModel.activeTab,
                                    isSelected: viewModel.selectedItem?.id == item.id,
                                    isHovered: hoveredItemID == item.id,
                                    isFavorited: viewModel.activeTab == .favorites || store.isFavorited(item),
                                    privacyMode: store.isPrivacyModeEnabled,
                                    isRevealed: viewModel.isRevealed(item),
                                    thumbnail: store.image(for: item),
                                    onSelect: {
                                        viewModel.selectItem(item.id)
                                    },
                                    onCopy: {
                                        onCopyItem(item)
                                    },
                                    onPreview: {
                                        viewModel.openImagePreview(item)
                                    },
                                    onToggleReveal: {
                                        viewModel.toggleReveal(item)
                                    },
                                    onToggleFavorite: {
                                        viewModel.toggleFavorite(item)
                                    },
                                    onRename: {
                                        viewModel.beginRename(item)
                                    },
                                    onDelete: {
                                        viewModel.delete(item)
                                    }
                                )
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering {
                                        hoveredItemID = item.id
                                    } else if hoveredItemID == item.id {
                                        hoveredItemID = nil
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                    }
                    .onChange(of: viewModel.scrollRequest) { _, request in
                        performScroll(request, using: proxy)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func performScroll(_ request: PanelViewModel.ScrollRequest, using proxy: ScrollViewProxy) {
        switch request.target {
        case .top:
            hoveredItemID = nil
            proxy.scrollTo(Self.listTopAnchorID, anchor: .top)
            // 面板从隐藏重新显示或刚清空搜索时，LazyVStack 可能在下一帧才完成布局，补滚一次确保回到顶部。
            DispatchQueue.main.async {
                guard viewModel.scrollRequest.token == request.token else { return }
                proxy.scrollTo(Self.listTopAnchorID, anchor: .top)
            }
        case .item(let itemID):
            if request.animated {
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(itemID, anchor: .center)
                }
            } else {
                proxy.scrollTo(itemID, anchor: .center)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: emptyIconName)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(emptyTitle)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            Text(emptySubtitle)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            if viewModel.kindFilter != .all {
                Button("查看全部") {
                    viewModel.selectKindFilter(.all)
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyIconName: String {
        if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "magnifyingglass"
        }
        if viewModel.kindFilter != .all {
            return iconName(for: viewModel.kindFilter)
        }
        return viewModel.activeTab == .history ? "doc.on.clipboard" : "star"
    }

    private var emptyTitle: String {
        if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "没有匹配的条目"
        }
        if viewModel.kindFilter != .all {
            return viewModel.activeTab == .history
                ? "暂无\(viewModel.kindFilter.title)记录"
                : "暂无收藏\(viewModel.kindFilter.title)"
        }
        return viewModel.activeTab == .history ? "暂无最近剪贴板记录" : "暂无收藏"
    }

    private var emptySubtitle: String {
        if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "试试更换关键词，或切换分类与「最近 / 收藏」。"
        }
        if viewModel.kindFilter != .all {
            return "切换其他分类或复制新的\(viewModel.kindFilter.title)内容后会自动出现在这里。"
        }
        return viewModel.activeTab == .history
            ? "复制文本、链接或图片后会自动出现在这里。"
            : "在「最近」列表中点击星标或按 ⌘D 即可收藏常用内容。"
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            if let message = viewModel.feedbackMessage {
                Text(message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            } else {
                Text(footerShortcutHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                store.toggleRecordingPaused()
            } label: {
                Label(
                    store.isRecordingPaused ? "恢复记录" : "暂停记录",
                    systemImage: store.isRecordingPaused ? "play.circle" : "pause.circle"
                )
                .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            if viewModel.activeTab == .history && !store.history.isEmpty {
                Button {
                    onConfirmClearHistory()
                } label: {
                    Label("清空最近", systemImage: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("设置 (⌘,)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var footerShortcutHint: String {
        if viewModel.selectedItem?.kind == .image {
            return store.isAutoPasteEnabled
                ? "↑↓ 选择 · Space/⌘Y 预览大图 · ↩ 粘贴或复制 · ⌘D 收藏 · Esc 关闭"
                : "↑↓ 选择 · Space/⌘Y 预览大图 · ↩ 复制 · ⌘D 收藏 · Esc 关闭"
        }
        return store.isAutoPasteEnabled
            ? "↑↓ 选择 · ↩/双击 粘贴或复制 · ⌘D 收藏 · ⌘P 钉住 · Esc 关闭"
            : "↑↓ 选择 · ↩ 复制 · ⌘D 收藏 · ⌘P 钉住 · Esc 关闭"
    }
}

private struct ClipboardItemRow: View {
    let item: ClipboardItem
    let tab: ClipboardTab
    let isSelected: Bool
    let isHovered: Bool
    let isFavorited: Bool
    let privacyMode: Bool
    let isRevealed: Bool
    let thumbnail: NSImage?

    let onSelect: () -> Void
    let onCopy: () -> Void
    let onPreview: () -> Void
    let onToggleReveal: () -> Void
    let onToggleFavorite: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var lastTapTime: Date?
    @State private var isThumbnailHovered = false

    private var isSensitive: Bool {
        SensitivePreview.looksSensitive(item)
    }

    private var isMasked: Bool {
        SensitivePreview.isMasked(item, privacyMode: privacyMode, isRevealed: isRevealed)
    }

    private var maskToggleHelpText: String {
        if isMasked {
            return (privacyMode || isSensitive) ? "临时查看原文 (⌘E)" : "显示完整内容 (⌘E)"
        }
        if isRevealed {
            return "重新遮罩 (⌘E)"
        }
        return item.kind == .image ? "遮罩预览 (⌘E)" : "隐藏中间字符 (⌘E)"
    }

    var body: some View {
        HStack(spacing: 10) {
            leadingVisual

            VStack(alignment: .leading, spacing: 3) {
                Text(SensitivePreview.maskedPrimaryText(for: item, privacyMode: privacyMode, isRevealed: isRevealed))
                    .font(.system(size: 13, weight: item.normalizedCustomTitle != nil ? .medium : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(item.kind.label)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                    if isSensitive {
                        Text("疑似敏感")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(isSelected ? Color.white.opacity(0.22) : Color.orange.opacity(0.16))
                            .foregroundStyle(isSelected ? .white : .orange)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    } else if item.isManuallyMasked && !isRevealed {
                        Text("已隐藏")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(isSelected ? Color.white.opacity(0.22) : Color.secondary.opacity(0.16))
                            .foregroundStyle(isSelected ? .white : .secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }

                    if let secondary = SensitivePreview.maskedSecondaryText(for: item, privacyMode: privacyMode, isRevealed: isRevealed) {
                        Text(secondary)
                            .font(.system(size: 11))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.82) : .secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(Self.relativeTimeString(for: item.updatedAt))
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.75) : .secondary)
                }
            }

            if isSelected || isHovered || isFavorited || isSensitive {
                HStack(spacing: 6) {
                    if item.kind == .image && (isSelected || isHovered) {
                        Button(action: onPreview) {
                            Image(systemName: "plus.magnifyingglass")
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("预览大图 (Space / ⌘Y)")
                    }

                    if isSelected || isHovered || isRevealed {
                        Button(action: onToggleReveal) {
                            Image(systemName: isMasked ? "eye" : "eye.slash")
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(maskToggleHelpText)
                    }

                    Button(action: onToggleFavorite) {
                        Image(systemName: isFavorited ? "star.fill" : "star")
                            .font(.system(size: 12))
                            .foregroundStyle(
                                isFavorited
                                    ? (isSelected ? Color.yellow : Color.orange)
                                    : (isSelected ? Color.white.opacity(0.85) : Color.secondary)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(isFavorited ? "取消收藏 (⌘D)" : "加入收藏 (⌘D)")

                    if tab == .favorites && (isSelected || isHovered) {
                        Button(action: onRename) {
                            Image(systemName: "pencil")
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("重命名")
                    }

                    if isSelected || isHovered {
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("删除 (⌘⌫)")
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(rowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            let now = Date()
            onSelect()
            if let lastTapTime, now.timeIntervalSince(lastTapTime) <= NSEvent.doubleClickInterval {
                self.lastTapTime = nil
                onCopy()
            } else {
                self.lastTapTime = now
            }
        }
    }

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.kind {
        case .image:
            if SensitivePreview.shouldMaskImage(
                privacyMode: privacyMode,
                isRevealed: isRevealed,
                isManuallyMasked: item.isManuallyMasked
            ) {
                Button(action: onPreview) {
                    iconBadge(systemName: "eye.slash", tint: .orange)
                }
                .buttonStyle(.plain)
                .help("查看图片预览 (Space / ⌘Y)")
            } else if let thumbnail {
                Button(action: onPreview) {
                    ZStack {
                        Color.clear
                            .frame(width: 44, height: 44)
                            .overlay {
                                Image(nsImage: thumbnail)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .allowsHitTesting(false)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                            )

                        if isThumbnailHovered {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.38))
                                .frame(width: 44, height: 44)
                            Image(systemName: "plus.magnifyingglass")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .frame(width: 44, height: 44)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { hovering in
                    isThumbnailHovered = hovering
                }
                .help("点击预览大图 (Space / ⌘Y)")
            } else {
                iconBadge(systemName: "photo", tint: .purple)
            }
        case .link:
            iconBadge(systemName: "link", tint: .blue)
        case .text:
            iconBadge(systemName: "doc.text", tint: .secondary)
        }
    }

    private func iconBadge(systemName: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.white.opacity(0.2) : tint.opacity(0.12))
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isSelected ? .white : tint)
        }
        .frame(width: 34, height: 34)
    }

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor
        }
        if isHovered {
            return Color.primary.opacity(0.06)
        }
        return Color.clear
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.unitsStyle = .short
        return formatter
    }()

    private static func relativeTimeString(for date: Date) -> String {
        let delta = Date().timeIntervalSince(date)
        if abs(delta) < 15 {
            return "刚刚"
        }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

private struct ImagePreviewOverlay: View {
    let item: ClipboardItem
    let image: NSImage?
    let imageIndex: Int
    let totalImages: Int
    let isFavorited: Bool
    let privacyMode: Bool
    let isRevealed: Bool
    let isAutoPasteEnabled: Bool
    let feedbackMessage: String?
    let zoom: PanelViewModel.ImagePreviewZoom

    let onFitScaleChange: (CGFloat) -> Void
    let onClose: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onToggleActualSize: () -> Void
    let onToggleReveal: () -> Void
    let onToggleFavorite: () -> Void
    let onCopy: () -> Void

    private var isImageMasked: Bool {
        SensitivePreview.shouldMaskImage(
            privacyMode: privacyMode,
            isRevealed: isRevealed,
            isManuallyMasked: item.isManuallyMasked
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            previewHeader
            Divider()
            previewCanvas
            Divider()
            previewFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }

    private var previewHeader: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("返回列表")
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("关闭预览 (Esc / Space)")

            VStack(alignment: .leading, spacing: 1) {
                Text(
                    SensitivePreview.maskedPrimaryText(
                        for: item,
                        privacyMode: privacyMode,
                        isRevealed: isRevealed
                    )
                )
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)

                if let meta = item.formattedImageMeta {
                    Text(meta)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if totalImages > 1 {
                HStack(spacing: 4) {
                    Button(action: onPrevious) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(imageIndex <= 0)
                    .opacity(imageIndex <= 0 ? 0.35 : 1)
                    .help("上一张图片 (← / ↑)")

                    Text("\(imageIndex + 1) / \(totalImages)")
                        .font(.system(size: 11, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36)

                    Button(action: onNext) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(imageIndex >= totalImages - 1)
                    .opacity(imageIndex >= totalImages - 1 ? 0.35 : 1)
                    .help("下一张图片 (→ / ↓)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var previewCanvas: some View {
        if isImageMasked {
            VStack(spacing: 10) {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.orange)
                Text("当前图片已遮罩")
                    .font(.system(size: 14, weight: .medium))
                Text(privacyMode ? "隐私模式已开启，可临时查看当前图片。" : "该图片已手动遮罩，可点击下方按钮恢复显示。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button(privacyMode ? "临时查看原图 (⌘E)" : "显示原图 (⌘E)", action: onToggleReveal)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.03))
        } else if let image {
            GeometryReader { geo in
                let availableWidth = max(1, geo.size.width - 28)
                let availableHeight = max(1, geo.size.height - 28)
                let imageWidth = max(1, image.size.width)
                let imageHeight = max(1, image.size.height)
                let fitScale = min(1.0, min(availableWidth / imageWidth, availableHeight / imageHeight))

                Group {
                    switch zoom {
                    case .fit:
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(
                                width: max(1, imageWidth * fitScale),
                                height: max(1, imageHeight * fitScale)
                            )
                            .shadow(color: Color.black.opacity(0.14), radius: 8, y: 2)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                onToggleActualSize()
                            }
                    case .scale(let factor):
                        let scaledWidth = max(1, imageWidth * factor)
                        let scaledHeight = max(1, imageHeight * factor)
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: scaledWidth, height: scaledHeight)
                                .shadow(color: Color.black.opacity(0.14), radius: 8, y: 2)
                                .padding(14)
                                .frame(
                                    minWidth: geo.size.width,
                                    minHeight: geo.size.height
                                )
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    onToggleActualSize()
                                }
                        }
                    }
                }
                .onAppear {
                    onFitScaleChange(fitScale)
                }
                .onChange(of: fitScale) { _, newValue in
                    onFitScaleChange(newValue)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.04))
        } else {
            VStack(spacing: 8) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("无法加载图片")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.03))
        }
    }

    private var previewFooter: some View {
        HStack(spacing: 10) {
            if !isImageMasked && image != nil {
                HStack(spacing: 4) {
                    Button(action: onZoomOut) {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 11.5))
                            .frame(width: 24, height: 22)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("缩小 (-)")

                    Button(action: onToggleActualSize) {
                        Text(zoom.label)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .frame(minWidth: 56)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("切换适应窗口 / 100% (双击图片 / 0 / 1)")

                    Button(action: onZoomIn) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 11.5))
                            .frame(width: 24, height: 22)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("放大 (+)")
                }
            }

            if let feedbackMessage {
                Text(feedbackMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else {
                Text("双击缩放 · ←→ 切换 · Esc 返回")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: onToggleFavorite) {
                Label(
                    isFavorited ? "已收藏" : "收藏",
                    systemImage: isFavorited ? "star.fill" : "star"
                )
                .font(.system(size: 11.5))
                .foregroundStyle(isFavorited ? Color.orange : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(isFavorited ? "取消收藏 (⌘D)" : "加入收藏 (⌘D)")

            Button(action: onCopy) {
                Label(
                    isAutoPasteEnabled ? "粘贴或复制" : "复制图片",
                    systemImage: "doc.on.doc"
                )
                .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help("复制或自动粘贴此图片 (↩)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DraggableWindowView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DraggableWindowView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
