import AppKit
import ClipboardCore
import ClipboardDiagnostics
import Foundation
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite("ClipboardCore 验收测试")
struct ClipboardCoreTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSyntheticPNG(width: Int, height: Int, color: NSColor) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    @Test("复制文本、链接与图片，并支持去重更新最近时间")
    func ingestTextLinkImageAndDeduplicate() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        let t3 = Date(timeIntervalSince1970: 1_700_000_120)
        let t4 = Date(timeIntervalSince1970: 1_700_000_180)

        let png = makeSyntheticPNG(width: 24, height: 16, color: .systemBlue)

        let textItem = store.ingest(.text("git status -sb"), now: t1)
        let linkItem = store.ingest(.link("https://example.com/docs"), now: t2)
        let imageItem = store.ingest(.image(pngData: png, width: 24, height: 16), now: t3)

        #expect(textItem?.kind == .text)
        #expect(linkItem?.kind == .link)
        #expect(imageItem?.kind == .image)
        #expect(store.history.count == 3)
        #expect(store.history[0].kind == .image)
        #expect(store.history[1].kind == .link)
        #expect(store.history[2].kind == .text)

        // 重复复制文本：更新最近时间并置顶，不产生重复记录。
        let deduped = store.ingest(.text("git status -sb"), now: t4)
        #expect(store.history.count == 3)
        #expect(deduped?.id == textItem?.id)
        #expect(store.history[0].id == textItem?.id)
        #expect(store.history[0].updatedAt == t4)
    }

    @Test("文本与链接分类以及关键词搜索")
    func classifyAndSearch() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(PasteboardExtractor.classifyText("   \n\t ") == nil)
        #expect(PasteboardExtractor.classifyText("https://example.org/path?q=1") == .link("https://example.org/path?q=1"))
        #expect(PasteboardExtractor.classifyText("普通多行文本\nhttps://example.org") == .text("普通多行文本\nhttps://example.org"))

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let cmd = store.ingest(.text("swift test --disable-xctest"))!
        _ = store.ingest(.link("https://example.com/swift-guide"))!
        store.toggleFavorite(for: cmd)
        let favID = store.favorites[0].id
        store.renameFavorite(id: favID, title: "常用测试命令")

        #expect(store.items(for: .history, matching: "swift").count == 2)
        #expect(store.items(for: .history, matching: "example.com").count == 1)
        #expect(store.items(for: .favorites, matching: "常用测试").count == 1)
        #expect(store.items(for: .favorites, matching: "常用测试 xctest").count == 1)
    }

    @Test("收藏独立于历史上限，清空历史与重启后仍保留完整文本与图片")
    func favoritesSurviveEvictionClearAndRestart() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storage = ClipboardStorage(baseDirectory: dir)
        let store = ClipboardStore(storage: storage)
        store.setMaxHistoryCount(10)

        let favPNG = makeSyntheticPNG(width: 32, height: 32, color: .systemGreen)
        let nonFavPNG = makeSyntheticPNG(width: 16, height: 16, color: .systemRed)

        let favText = store.ingest(.text("kubectl get pods -A"))!
        let favImage = store.ingest(.image(pngData: favPNG, width: 32, height: 32))!
        let nonFavImage = store.ingest(.image(pngData: nonFavPNG, width: 16, height: 16))!

        #expect(store.toggleFavorite(for: favText) == true)
        #expect(store.toggleFavorite(for: favImage) == true)

        // 写入足够多的新历史使上述条目因上限被淘汰。
        for i in 1...12 {
            store.ingest(.text("合成历史条目 \(i)"))
        }

        #expect(store.history.count == 10)
        #expect(store.favorites.count == 2)
        // 未收藏图片已被淘汰并清理，收藏图片仍在磁盘上。
        #expect(FileManager.default.fileExists(atPath: storage.imageURL(for: favImage.imageFileName!).path))
        #expect(!FileManager.default.fileExists(atPath: storage.imageURL(for: nonFavImage.imageFileName!).path))

        // 清空最近历史后，收藏及收藏图片必须完整保留。
        store.clearHistory()
        #expect(store.history.isEmpty)
        #expect(store.favorites.count == 2)
        #expect(FileManager.default.fileExists(atPath: storage.imageURL(for: favImage.imageFileName!).path))

        // 模拟应用重启：重新从磁盘加载。
        let restartedStore = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        #expect(restartedStore.history.isEmpty)
        #expect(restartedStore.favorites.count == 2)
        let restoredImageFav = restartedStore.favorites.first { $0.kind == .image }
        #expect(restoredImageFav != nil)
        #expect(restartedStore.image(for: restoredImageFav!) != nil)
        #expect(restartedStore.storage.loadImageData(fileName: restoredImageFav!.imageFileName!) == favPNG)
    }

    @Test("暂停记录期间不写入历史，恢复后正常记录")
    func pauseAndResumeRecording() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        store.setRecordingPaused(true)
        #expect(store.ingest(.text("暂停期间的文本")) == nil)
        #expect(store.history.isEmpty)

        store.setRecordingPaused(false)
        #expect(store.ingest(.text("恢复后的文本")) != nil)
        #expect(store.history.count == 1)
    }

    @Test("敏感、临时与自动生成标记内容不会被记录")
    func filterSensitiveAndTransientTypes() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        for marker in [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            PasteboardFilter.internalCopyType.rawValue,
        ] {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("synthetic-secret-placeholder", forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
            board.writeObjects([item])

            #expect(PasteboardFilter.shouldIgnore(pasteboard: board))
            #expect(PasteboardExtractor.extract(from: board) == nil)
        }
    }

    @Test("选中历史重新复制回系统剪贴板不会产生重复记录")
    func copyBackDoesNotDuplicate() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let monitor = PasteboardMonitor(
            pasteboard: board,
            store: store,
            pollInterval: 10,
            stabilizationDelay: 0
        )

        let first = store.ingest(.text("第一条文本"))!
        _ = store.ingest(.text("第二条文本"))!

        let copied = store.copyToPasteboard(first, pasteboard: board)
        #expect(copied)
        #expect(board.string(forType: .string) == "第一条文本")

        monitor.pollOnce()
        #expect(store.history.count == 2)
        // 顺序保持不变且无重复记录。
        #expect(store.history[0].text == "第二条文本")
        #expect(store.history[1].text == "第一条文本")
    }

    @Test("划词翻译瞬态复制并恢复原剪贴板时不会污染历史")
    func transientCopyAndRestoreDoesNotPolluteHistory() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        // 初始系统剪贴板已有内容，并已记录在历史中。
        board.clearContents()
        board.setString("原剪贴板内容", forType: .string)

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        store.ingest(.text("原剪贴板内容"))

        let monitor = PasteboardMonitor(
            pasteboard: board,
            store: store,
            pollInterval: 10,
            stabilizationDelay: 0.12
        )

        // 模拟 Hotkey SelectionPasteboard.readByCopying：
        // 1) 临时写入划词文本；2) 监听层刚好在此刻轮询到变化；3) 30ms 后恢复原剪贴板。
        board.clearContents()
        board.setString("临时划词翻译文本", forType: .string)
        monitor.pollOnce()

        try await Task.sleep(for: .milliseconds(30))
        board.clearContents()
        board.setString("原剪贴板内容", forType: .string)

        // 等待防抖窗口结束。
        try await Task.sleep(for: .milliseconds(250))

        #expect(store.history.count == 1)
        #expect(store.history[0].text == "原剪贴板内容")
        #expect(!store.history.contains { $0.text == "临时划词翻译文本" })
    }

    @Test("诊断日志默认策略：Dev 默认开启，正式版默认关闭")
    func diagnosticsDefaultPolicy() {
        #expect(ClipboardDiagnostics.resolveEnabled(saved: nil, channel: .dev) == true)
        #expect(ClipboardDiagnostics.resolveEnabled(saved: nil, channel: .release) == false)
        #expect(ClipboardDiagnostics.resolveEnabled(saved: false, channel: .dev) == false)
        #expect(ClipboardDiagnostics.resolveEnabled(saved: true, channel: .release) == true)
    }

    @Test("诊断日志导出、筛选、清除与严格脱敏验证")
    func diagnosticsExportFilterClearAndRedaction() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logsRoot = dir.appendingPathComponent("logs", isDirectory: true)
        let storeRoot = dir.appendingPathComponent("store", isDirectory: true)
        let exportURL = dir.appendingPathComponent("export.json", isDirectory: false)
        let failureExportURL = dir.appendingPathComponent("failures.json", isDirectory: false)

        let isolatedDomain = "dev.clipboard.app.test.\(UUID().uuidString)"
        let diagnostics = ClipboardDiagnostics(
            baseDirectory: logsRoot,
            preferenceDomain: isolatedDomain,
            forceEnableProcessRecording: true
        )
        defer {
            diagnostics.clearSavedPreference()
            let plistURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/\(isolatedDomain).plist")
            try? FileManager.default.removeItem(at: plistURL)
        }
        try diagnostics.setEnabled(true)

        let store = ClipboardStore(
            storage: ClipboardStorage(baseDirectory: storeRoot),
            diagnostics: diagnostics
        )

        let syntheticText = "SYNTHETIC_SECRET_CLIPBOARD_BODY_991827"
        let syntheticURL = "https://synthetic.example.invalid/token/abc987"
        let syntheticTitle = "SYNTHETIC_FAVORITE_TITLE_4421"
        let syntheticPNG = makeSyntheticPNG(width: 20, height: 20, color: .systemTeal)

        let textItem = store.ingest(.text(syntheticText))!
        let linkItem = store.ingest(.link(syntheticURL))!
        let imageItem = store.ingest(.image(pngData: syntheticPNG, width: 20, height: 20))!
        store.toggleFavorite(for: textItem)
        store.renameFavorite(id: store.favorites[0].id, title: syntheticTitle)
        store.setRecordingPaused(true)
        _ = store.ingest(.text("SYNTHETIC_PAUSED_SHOULD_NOT_RECORD"))
        store.setRecordingPaused(false)
        store.clearHistory()
        diagnostics.record(.warning, module: "monitor", event: "skipped_access_denied", errorCode: "pasteboard_access_denied")

        let totalExported = try await diagnostics.export(to: exportURL)
        #expect(totalExported > 0)

        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        for forbidden in [
            syntheticText,
            syntheticURL,
            syntheticTitle,
            textItem.contentHash,
            linkItem.contentHash,
            imageItem.contentHash,
            "SYNTHETIC_PAUSED_SHOULD_NOT_RECORD",
            homePath,
        ] {
            #expect(!exportedText.contains(forbidden))
        }

        let failureCount = try await diagnostics.export(to: failureExportURL, module: "monitor", failuresOnly: true)
        #expect(failureCount >= 1)

        try await diagnostics.clear()
        let afterClearURL = dir.appendingPathComponent("after-clear.json", isDirectory: false)
        let afterClearCount = try await diagnostics.export(to: afterClearURL)
        #expect(afterClearCount == 0)
    }

    @Test("从多种剪贴板来源提取图片：PNG/JPEG、浏览器附带链接的 TIFF、访达图片文件，并排除普通文件图标与富文本")
    func extractImagesFromRealWorldPasteboardSources() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        let png = makeSyntheticPNG(width: 28, height: 18, color: .systemOrange)
        let image = NSImage(data: png)!
        let tiff = image.tiffRepresentation!
        let bitmap = NSBitmapImageRep(data: tiff)!
        let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!

        // 1. 直接 JPEG 数据（附带文件名文本）
        board.clearContents()
        let jpegItem = NSPasteboardItem()
        jpegItem.setData(jpeg, forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))
        jpegItem.setString("sample.jpg", forType: .string)
        board.writeObjects([jpegItem])
        if case .image(_, let w, let h) = PasteboardExtractor.extract(from: board) {
            #expect(w == 28 && h == 18)
        } else {
            Issue.record("应当从 JPEG 剪贴板提取出图片")
        }

        // 2. 浏览器/聊天软件复制图片：TIFF + 图片链接，无 RTF
        board.clearContents()
        let browserItem = NSPasteboardItem()
        browserItem.setData(tiff, forType: .tiff)
        browserItem.setString("https://example.com/photo.png", forType: .string)
        board.writeObjects([browserItem])
        if case .image(_, let w, let h) = PasteboardExtractor.extract(from: board) {
            #expect(w == 28 && h == 18)
        } else {
            Issue.record("应当优先提取浏览器/聊天软件复制的图片而非链接")
        }

        // 3. 访达复制单个本地图片文件
        let imageFileURL = dir.appendingPathComponent("synthetic-photo.png")
        try png.write(to: imageFileURL)
        board.clearContents()
        board.writeObjects([imageFileURL as NSURL])
        if case .image(_, let w, let h) = PasteboardExtractor.extract(from: board) {
            #expect(w == 28 && h == 18)
        } else {
            Issue.record("应当支持提取访达复制的本地图片文件")
        }

        // 4. 访达复制非图片文件（附带文件图标 TIFF）不应误判为图片
        let textFileURL = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: textFileURL)
        board.clearContents()
        let nonImageFileItem = NSPasteboardItem()
        nonImageFileItem.setString(textFileURL.absoluteString, forType: .fileURL)
        nonImageFileItem.setString("notes.txt", forType: .string)
        nonImageFileItem.setData(tiff, forType: .tiff)
        board.writeObjects([nonImageFileItem])
        #expect(PasteboardExtractor.extract(from: board) == .text("notes.txt"))

        // 5. 富文本复制（RTF + 纯文本 + 渲染预览 TIFF）应保持为文本而非图片
        board.clearContents()
        let rtfItem = NSPasteboardItem()
        rtfItem.setData(Data("{\\rtf1 hello}".utf8), forType: .rtf)
        rtfItem.setString("富文本正文", forType: .string)
        rtfItem.setData(tiff, forType: .tiff)
        board.writeObjects([rtfItem])
        #expect(PasteboardExtractor.extract(from: board) == .text("富文本正文"))

        // 6. 微信等沙盒应用复制图片（file-url 指向受保护 Containers 目录 + 剪贴板附带 TIFF），
        //    必须绕过容器磁盘文件读取，直接从剪贴板提取图片，避免触发 macOS 数据访问拦截。
        let protectedURL = URL(fileURLWithPath: "/Users/example/Library/Containers/com.example.chat/Data/temp.jpg")
        #expect(PasteboardExtractor.isProtectedAppContainerPath(protectedURL))
        board.clearContents()
        let wechatLikeItem = NSPasteboardItem()
        wechatLikeItem.setString(protectedURL.absoluteString, forType: .fileURL)
        wechatLikeItem.setData(tiff, forType: .tiff)
        board.writeObjects([wechatLikeItem])
        if case .image(_, let w, let h) = PasteboardExtractor.extract(from: board) {
            #expect(w == 28 && h == 18)
        } else {
            Issue.record("应当直接从剪贴板提取受保护容器应用的图片而不访问其磁盘容器")
        }
    }

    @Test("隐私保护展示：自动推断长高熵密钥并掐头去尾遮罩，隐私模式保留辨识度，菜单栏隐藏设置跨重启持久化")
    func privacyModeAndSensitivePreviewMasking() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let prefixSecret = "sk-synthetic_demo_token_1234567890abcdef"
        let randomSecret = "a8F2k9Lm3Pq7Rt5Vx1Yz4Bc6De8Gh0Jk"
        let envSecret = "API_KEY=mySuperSecretValue987654"
        let dbURL = "postgres://admin:mySecretPass@db.example.com/app"
        let normal = "git status -sb"
        let uuidText = "550e8400-e29b-41d4-a716-446655440000"
        let link = "https://example.com/private/path"
        let png = makeSyntheticPNG(width: 24, height: 24, color: .systemIndigo)

        let prefixItem = store.ingest(.text(prefixSecret))!
        let randomItem = store.ingest(.text(randomSecret))!
        let envItem = store.ingest(.text(envSecret))!
        let dbItem = store.ingest(.text(dbURL))!
        let normalItem = store.ingest(.text(normal))!
        let uuidItem = store.ingest(.text(uuidText))!
        let linkItem = store.ingest(.link(link))!
        let imageItem = store.ingest(.image(pngData: png, width: 24, height: 24))!

        // 1. 前缀密钥、自动推断的长高熵随机串、KEY=VALUE、含密码连接串均被识别并掐头去尾遮罩
        #expect(SensitivePreview.looksSensitive(prefixItem))
        #expect(SensitivePreview.looksSensitive(randomItem))
        #expect(SensitivePreview.looksSensitive(envItem))
        #expect(SensitivePreview.looksSensitive(dbItem))
        #expect(!SensitivePreview.looksSensitive(normalItem))
        #expect(!SensitivePreview.looksSensitive(uuidItem))

        let maskedPrefix = SensitivePreview.maskedPrimaryText(for: prefixItem, privacyMode: false, isRevealed: false)
        #expect(maskedPrefix == "sk-syn••••••cdef")
        let maskedRandom = SensitivePreview.maskedPrimaryText(for: randomItem, privacyMode: false, isRevealed: false)
        #expect(maskedRandom == "a8F2••••••h0Jk")
        let maskedEnv = SensitivePreview.maskedPrimaryText(for: envItem, privacyMode: false, isRevealed: false)
        #expect(maskedEnv.hasPrefix("API_KEY=myS••••••654"))
        let maskedDB = SensitivePreview.maskedPrimaryText(for: dbItem, privacyMode: false, isRevealed: false)
        #expect(maskedDB == "postgres://admin:••••••@db.example.com/app")

        // 临时展开后可见原文，存储原文未被修改
        #expect(SensitivePreview.maskedPrimaryText(for: randomItem, privacyMode: false, isRevealed: true) == randomSecret)
        #expect(randomItem.text == randomSecret)

        // 2. 隐私模式：普通文本掐头去尾、链接保留域名隐藏路径、图片遮罩
        store.setPrivacyModeEnabled(true)
        #expect(store.isPrivacyModeEnabled)
        let maskedNormal = SensitivePreview.maskedPrimaryText(for: normalItem, privacyMode: true, isRevealed: false)
        #expect(maskedNormal.hasPrefix("git") && maskedNormal.contains("••••••") && maskedNormal.hasSuffix("-sb"))
        let maskedLink = SensitivePreview.maskedPrimaryText(for: linkItem, privacyMode: true, isRevealed: false)
        #expect(maskedLink == "https://example.com/••••••")
        #expect(SensitivePreview.shouldMaskImage(privacyMode: true, isRevealed: false))
        #expect(!SensitivePreview.shouldMaskImage(privacyMode: true, isRevealed: true))
        #expect(SensitivePreview.maskedPrimaryText(for: imageItem, privacyMode: true, isRevealed: false).contains("已遮罩图片"))

        // 3. 隐藏顶部菜单栏图标设置跨重启持久化
        store.setMenuBarIconHidden(true)
        let reloaded = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        #expect(reloaded.isMenuBarIconHidden == true)
        #expect(reloaded.isPrivacyModeEnabled == true)
    }

    @Test("输入框焦点识别与自动粘贴设置持久化（兼容旧版配置默认值）")
    func focusedInputDetectionAndAutoPasteSettingsPersistence() throws {
        // 1. 标准可编辑输入框、搜索框、密码框与富文本 contenteditable
        #expect(FocusedElementSnapshot(role: "AXTextField", isValueSettable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXTextArea", isValueSettable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXComboBox", isValueSettable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXTextField", subrole: "AXSecureTextField", isValueSettable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXGroup", isEditable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXStaticText", ancestorIsEditable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXTextArea", hasInsertionPoint: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXGroup", ancestorIsEditable: true).isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXWebArea", ancestorIsEditable: true).isEditableTextInput)

        // 2. 非输入框、只读文本、禁用输入框与普通网页区域应返回 false
        #expect(!FocusedElementSnapshot(role: "AXTextField", isEnabled: false, isValueSettable: true).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXTextArea", isEditable: false, isValueSettable: true).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXTextArea", isValueSettable: false, hasInsertionPoint: false).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXTextArea", isValueSettable: false, hasInsertionPoint: false, ancestorIsEditable: true).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXWebArea", isEditable: false).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXWebArea").isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXStaticText", ancestorIsEditable: false).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXStaticText", isEditable: false, ancestorIsEditable: true).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXButton", ancestorIsEditable: true).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXLink", ancestorIsEditable: true).isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXOutline").isEditableTextInput)

        // 3. 终端与自绘聊天应用识别：主视图/缺失焦点视为可输入，但普通按钮与只读控件不误判
        #expect(FocusedElementSnapshot(role: "AXTextArea", applicationBundleIdentifier: "com.apple.Terminal").isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXGroup", applicationBundleIdentifier: "com.mitchellh.ghostty").isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXButton", applicationBundleIdentifier: "com.apple.Terminal").isEditableTextInput)
        #expect(FocusedElementSnapshot(role: nil, applicationBundleIdentifier: "com.tencent.xinWeChat").isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXWindow", applicationBundleIdentifier: "com.tencent.xinWeChat").isEditableTextInput)
        #expect(FocusedElementSnapshot(role: "AXGroup", applicationBundleIdentifier: "com.tencent.xinWeChat").isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXButton", applicationBundleIdentifier: "com.tencent.xinWeChat").isEditableTextInput)
        #expect(!FocusedElementSnapshot(role: "AXWindow", isEditable: false, applicationBundleIdentifier: "com.tencent.xinWeChat").isEditableTextInput)

        // 4. 旧版配置缺失 autoPasteToFocusedInput / autoPasteWithoutInputCheck 字段时使用默认值，修改后跨重启持久化
        let legacyJSON = Data("""
        {"maxHistoryCount":50,"isRecordingPaused":false,"isPrivacyModeEnabled":false,"hideMenuBarIcon":false}
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(ClipboardSettings.self, from: legacyJSON)
        #expect(decodedLegacy.autoPasteToFocusedInput == true)
        #expect(decodedLegacy.autoPasteWithoutInputCheck == false)

        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        #expect(store.isAutoPasteEnabled == true)
        #expect(store.isAutoPasteWithoutInputCheckEnabled == false)
        store.setAutoPasteEnabled(false)
        store.setAutoPasteWithoutInputCheck(true)
        #expect(store.isAutoPasteEnabled == false)
        #expect(store.isAutoPasteWithoutInputCheckEnabled == true)

        let reloaded = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        #expect(reloaded.isAutoPasteEnabled == false)
        #expect(reloaded.isAutoPasteWithoutInputCheckEnabled == true)
    }

    @Test("密码判断优化：识别 12+ 位自动生成密码，同时排除 npm 包名、路径与常见标识符误判")
    func passwordDetectionPrecisionAndRecall() {
        let shouldDetect: [String] = [
            "uA^6o7uRPTMXn0hS",
            "K9$mP2#vL5@xQ8!n",
            "p@5sW0rd!9xQ",
            "7fG9kL2mP4qR8sT1",
            "x9K2mP7qR4wZ",
            "c4H9pL-w7Mx2R-q8Vn5K",
            "bavfep-3kyjxo-gyvMot",
            "hupxev-7rybmo-cyvKyt",
            "xehqut-5fybga-cuvMod",
            "9kL2mP4,qR8sT1vX",
            "uA6o7uR,PTMXn0hS",
            "whsec_8f9a2b3c4d5e6f7a8b9c0d1e2f3a4b5c",
            "SEC_8F9A2B3C4D5E6F7A8B9C0D1E2F3A4B5C",
            "8F3K-9X2M-4P7Q-6W1Z-3N5B",
            "Q7#vL2!nM9&pR4*xT6@wY1",
            "d41d8cd98f00b204e9800998ecf8427e",
            "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A",
            "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            "k9m2p7q4r8w3z6x1n5b2j7h4",
        ]
        for secret in shouldDetect {
            #expect(SensitivePreview.looksSensitive(text: secret), "应当识别为密码/密钥：\(secret)")
        }
        #expect(SensitivePreview.redactSensitivePreview("uA^6o7uRPTMXn0hS") == "uA^6••••••n0hS")

        let shouldIgnore: [String] = [
            "@wonderwhy-er/desktop-commander",
            "@types/react-dom",
            "@anthropic-ai/claude-code",
            "@scope/pkg-name@1.2.3",
            "desktop-commander-configuration",
            "ClipboardPanelController",
            "NSApplicationDidBecomeActiveNotification",
            "my_super_long_snake_case_variable_name",
            "MAX_CLIPBOARD_HISTORY_RETENTION_COUNT",
            "com.apple.systempreferences.security",
            "org.nspasteboard.ConcealedType",
            "Sources/ClipboardCore/SensitivePreview.swift",
            "feature/issue-6-password-detection",
            "user.name+dev@company-domain.com",
            "git@github.com:kirktools/clipboard.git",
            "550e8400-e29b-41d4-a716-446655440000",
            "2026-12-18T19:35:58.123456Z",
            "v1.2.3-beta.1+build.20261218",
            "--enable-experimental-feature-flag",
            "Chrome/131.0.6778.204",
            "swift-6.0.3-RELEASE-ubuntu24.04",
            "utf-8;q=0.9,iso-8859-1;q=0.8",
            "text/html,application/xhtml+xml;q=0.9",
            "00000000000000000000000000000000",
            "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            "HelloWorld2026!",
            "ghcr.io/kirktools/clipboard:v0.1.8",
            "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
            String(repeating: "aB3$cD5^", count: 70),
        ]
        for normal in shouldIgnore {
            #expect(!SensitivePreview.looksSensitive(text: normal), "不应误判为密码/密钥：\(normal)")
        }
    }

    @Test("手动遮罩切换：完整内容支持隐藏中间字符与反向恢复，收藏同步且跨重启持久化")
    func manualMaskToggleAndPersistence() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let plainSecret = "myPass2026!"
        let link = "https://example.com/account/billing"
        let png = makeSyntheticPNG(width: 24, height: 24, color: .systemTeal)

        let textItem = store.ingest(.text(plainSecret))!
        let linkItem = store.ingest(.link(link))!
        let imageItem = store.ingest(.image(pngData: png, width: 24, height: 24))!
        store.toggleFavorite(for: textItem)

        // 默认完整展示
        #expect(!SensitivePreview.looksSensitive(textItem))
        #expect(!SensitivePreview.isMasked(textItem, privacyMode: false, isRevealed: false))
        #expect(SensitivePreview.maskedPrimaryText(for: textItem, privacyMode: false, isRevealed: false) == plainSecret)

        // 手动切换为隐藏中间字符（同步历史与收藏）
        #expect(store.toggleManuallyMasked(for: textItem) == true)
        let maskedTextItem = try #require(store.history.first { $0.id == textItem.id })
        let maskedFavItem = try #require(store.favorites.first { $0.contentHash == textItem.contentHash })
        #expect(maskedTextItem.isManuallyMasked == true)
        #expect(maskedFavItem.isManuallyMasked == true)
        #expect(SensitivePreview.isMasked(maskedTextItem, privacyMode: false, isRevealed: false))
        let maskedText = SensitivePreview.maskedPrimaryText(for: maskedTextItem, privacyMode: false, isRevealed: false)
        #expect(maskedText == "my••••••6!")
        #expect(SensitivePreview.maskedSecondaryText(for: maskedTextItem, privacyMode: false, isRevealed: false) == "已手动隐藏中间字符 · 按 ⌘E 查看完整内容")
        #expect(maskedTextItem.text == plainSecret)

        // 链接与图片同样支持手动遮罩
        #expect(store.toggleManuallyMasked(for: linkItem) == true)
        let maskedLinkItem = try #require(store.history.first { $0.id == linkItem.id })
        #expect(SensitivePreview.maskedPrimaryText(for: maskedLinkItem, privacyMode: false, isRevealed: false) == "https://example.com/••••••")

        #expect(store.toggleManuallyMasked(for: imageItem) == true)
        let maskedImageItem = try #require(store.history.first { $0.id == imageItem.id })
        #expect(SensitivePreview.shouldMaskImage(privacyMode: false, isRevealed: false, isManuallyMasked: maskedImageItem.isManuallyMasked))
        #expect(!SensitivePreview.shouldMaskImage(privacyMode: false, isRevealed: true, isManuallyMasked: maskedImageItem.isManuallyMasked))
        #expect(SensitivePreview.maskedSecondaryText(for: maskedImageItem, privacyMode: false, isRevealed: false) == "已手动遮罩 · 按 ⌘E 查看完整内容")

        // 跨重启持久化
        let reloaded = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let reloadedText = try #require(reloaded.history.first { $0.id == textItem.id })
        let reloadedFav = try #require(reloaded.favorites.first { $0.contentHash == textItem.contentHash })
        #expect(reloadedText.isManuallyMasked == true)
        #expect(reloadedFav.isManuallyMasked == true)

        // 再次切换恢复完整展示（使用旧值快照也能正确读取 Store 实时状态来回切换）
        #expect(reloaded.toggleManuallyMasked(for: textItem) == false)
        let unmaskedText = try #require(reloaded.history.first { $0.id == textItem.id })
        let unmaskedFav = try #require(reloaded.favorites.first { $0.contentHash == textItem.contentHash })
        #expect(unmaskedText.isManuallyMasked == false)
        #expect(unmaskedFav.isManuallyMasked == false)
        #expect(!SensitivePreview.isMasked(unmaskedText, privacyMode: false, isRevealed: false))
        #expect(SensitivePreview.maskedPrimaryText(for: unmaskedText, privacyMode: false, isRevealed: false) == plainSecret)

        // 对同一份旧快照连续调用 toggleManuallyMasked，可正常来回切换
        #expect(reloaded.toggleManuallyMasked(for: textItem) == true)
        #expect(reloaded.history.first { $0.id == textItem.id }?.isManuallyMasked == true)
        #expect(reloaded.favorites.first { $0.contentHash == textItem.contentHash }?.isManuallyMasked == true)

        // 清空历史后重新 ingest 已收藏且手动隐藏的内容，应继承收藏的手动遮罩状态
        reloaded.clearHistory()
        #expect(reloaded.history.isEmpty)
        let reingested = try #require(reloaded.ingest(.text(plainSecret)))
        #expect(reingested.isManuallyMasked == true)

        // 旧版快照（不含 isManuallyMasked 字段）向后兼容解码
        let legacyJSON = """
        {
          "id": "550e8400-e29b-41d4-a716-446655440000",
          "kind": "text",
          "text": "legacy item",
          "contentHash": "abc123",
          "createdAt": 0,
          "updatedAt": 0
        }
        """
        let decoded = try JSONDecoder().decode(ClipboardItem.self, from: Data(legacyJSON.utf8))
        #expect(decoded.isManuallyMasked == false)
    }

    @Test("按类型分类筛选与各分类计数（含关键词组合与收藏页）")
    func filterByKindAndCounts() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storage: ClipboardStorage(baseDirectory: dir))
        let png1 = makeSyntheticPNG(width: 40, height: 30, color: .systemBlue)
        let png2 = makeSyntheticPNG(width: 80, height: 60, color: .systemOrange)

        let text1 = try #require(store.ingest(.text("swift build --release")))
        _ = try #require(store.ingest(.text("普通笔记内容")))
        let link1 = try #require(store.ingest(.link("https://swift.org/documentation")))
        let img1 = try #require(store.ingest(.image(pngData: png1, width: 40, height: 30)))
        let img2 = try #require(store.ingest(.image(pngData: png2, width: 80, height: 60)))

        store.toggleFavorite(for: text1)
        store.toggleFavorite(for: img1)
        if let favImgID = store.favorites.first(where: { $0.contentHash == img1.contentHash })?.id {
            store.renameFavorite(id: favImgID, title: "swift 架构图")
        }

        // 最近历史各分类计数与筛选
        let historyCounts = store.kindCounts(for: .history)
        #expect(historyCounts[.all] == 5)
        #expect(historyCounts[.text] == 2)
        #expect(historyCounts[.link] == 1)
        #expect(historyCounts[.image] == 2)

        #expect(store.items(for: .history, matching: "", kindFilter: .all).count == 5)
        #expect(store.items(for: .history, matching: "", kindFilter: .text).allSatisfy { $0.kind == .text })
        #expect(store.items(for: .history, matching: "", kindFilter: .text).count == 2)
        #expect(store.items(for: .history, matching: "", kindFilter: .link).map(\.id) == [link1.id])
        #expect(store.items(for: .history, matching: "", kindFilter: .image).map(\.id) == [img2.id, img1.id])

        // 关键词 + 分类组合筛选
        let swiftCounts = store.kindCounts(for: .history, matching: "swift")
        #expect(swiftCounts[.all] == 2)
        #expect(swiftCounts[.text] == 1)
        #expect(swiftCounts[.link] == 1)
        #expect(swiftCounts[.image] == 0)
        #expect(store.items(for: .history, matching: "swift", kindFilter: .text).map(\.id) == [text1.id])
        #expect(store.items(for: .history, matching: "swift", kindFilter: .link).map(\.id) == [link1.id])
        #expect(store.items(for: .history, matching: "swift", kindFilter: .image).isEmpty)

        // 收藏页分类筛选与自定义标题搜索
        let favCounts = store.kindCounts(for: .favorites, matching: "swift")
        #expect(favCounts[.all] == 2)
        #expect(favCounts[.text] == 1)
        #expect(favCounts[.image] == 1)
        #expect(store.items(for: .favorites, matching: "swift", kindFilter: .image).count == 1)
        #expect(store.items(for: .favorites, matching: "", kindFilter: .link).isEmpty)
    }
}
