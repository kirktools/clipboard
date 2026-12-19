import Foundation

/// 展示层隐私脱敏辅助：自动推断常见密钥、令牌、高熵随机串、私钥与含密码连接串，
/// 采用「掐头去尾隐藏中间」的方式保留可辨识性，同时防止完整凭据暴露在屏幕上。
/// 仅影响界面展示，不改动剪贴板原始内容；无法保证识别所有密码或私密文本。
public enum SensitivePreview {
    private static let structuredSecretPatterns: [NSRegularExpression] = [
        // 常见服务商 API Key / Token 前缀
        try! NSRegularExpression(
            pattern: #"(?:^|[\s"'=:])(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9_]{16,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|(?:AKIA|ASIA)[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{20,}|ya29\.[0-9A-Za-z_-]{20,}|hf_[A-Za-z0-9]{20,}|npm_[A-Za-z0-9]{20,}|pypi-[A-Za-z0-9_-]{20,})"#
        ),
        // JWT
        try! NSRegularExpression(
            pattern: #"eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#
        ),
        // Authorization: Bearer / Basic
        try! NSRegularExpression(
            pattern: #"(?i)\b(?:bearer|basic)\s+[A-Za-z0-9._~+/=-]{16,}"#
        ),
        // PEM 私钥块
        try! NSRegularExpression(
            pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#
        ),
    ]

    private static let keyValueSecretRegex = try! NSRegularExpression(
        pattern: #"(?i)(\b[A-Z0-9_]*(?:PASSWORD|PASSWD|SECRET|API_?KEY|ACCESS_?KEY|PRIVATE_?KEY|AUTH_?TOKEN|CLIENT_?SECRET)\s*[:=]\s*["']?)([^\s"'`]{6,})(["']?)"#
    )

    private static let credentialURLRegex = try! NSRegularExpression(
        pattern: #"([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+:)([^/\s@]{3,})(@)"#
    )

    private static let pureHexRegex = try! NSRegularExpression(
        pattern: #"^[0-9a-fA-F]{32,}$"#
    )

    private static let appleStrongPasswordRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9]{5,7}(?:-[A-Za-z0-9]{5,7}){2,3}$"#
    )

    private static let nonSecretTokenPatterns: [NSRegularExpression] = [
        // URL / URI / 常见 scheme（含密码连接串已在上游 credentialURLRegex 命中）
        try! NSRegularExpression(pattern: #"^(?:[a-zA-Z][a-zA-Z0-9+.-]*://|(?:mailto|tel|data):)"#, options: [.caseInsensitive]),
        // 邮箱地址
        try! NSRegularExpression(pattern: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#),
        // Git SSH / SCP 风格仓库地址（如 git@github.com:owner/repo.git）
        try! NSRegularExpression(pattern: #"^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:[A-Za-z0-9._/-]+$"#),
        // npm scoped package（如 @wonderwhy-er/desktop-commander、@types/node@22.0.0）
        try! NSRegularExpression(pattern: #"^@[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*(?:@[A-Za-z0-9._^~>=<+-]+)?$"#),
        // ISO-8601 日期与时间戳
        try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}(?:[T_]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$"#),
        // 语义化版本号（如 v1.2.3-beta.1+build.20261218）
        try! NSRegularExpression(pattern: #"^v?\d+\.\d+(?:\.\d+)?(?:-[A-Za-z0-9.-]+)?(?:\+[A-Za-z0-9.-]+)?$"#),
        // 产品/版本号路径（如 Chrome/131.0.6778.204）
        try! NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9._-]*/v?\d+(?:\.\d+){1,3}(?:-[A-Za-z0-9.-]+)?$"#),
        // 常见哈希摘要（如 sha256:e3b0c442...）
        try! NSRegularExpression(pattern: #"^(?:md5|sha1|sha256|sha384|sha512):[0-9a-f]{32,}$"#, options: [.caseInsensitive]),
        // 域名 / 反向 DNS Bundle ID（如 com.apple.systempreferences.security）
        try! NSRegularExpression(pattern: #"^[a-z][a-z0-9-]*\.[a-z][a-z0-9-]*(?:\.[A-Za-z0-9_-]+)+$"#),
        // HTTP / MIME 参数列表（要求至少包含一个 ;key=value 参数段，如 utf-8;q=0.9,iso-8859-1;q=0.8）
        try! NSRegularExpression(pattern: #"^(?=.*;[A-Za-z0-9_-]+=)[A-Za-z0-9./_+*-]+(?:;[A-Za-z0-9_-]+=[A-Za-z0-9._-]+|,[A-Za-z0-9./_+*-]+)+$"#),
        // Windows 盘符路径
        try! NSRegularExpression(pattern: #"^[A-Za-z]:\\"#),
    ]

    private static let pathSafeCharsRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9._/\\-]+$"#
    )

    private static let commonFileExtensionRegex = try! NSRegularExpression(
        pattern: #"\.(?:swift|ts|tsx|js|jsx|mjs|cjs|py|go|rs|java|kt|c|cc|cpp|h|hpp|m|mm|rb|php|sh|zsh|bash|md|txt|json|ya?ml|toml|xml|html|css|scss|sql|png|jpe?g|gif|svg|webp|pdf|zip|tar|gz|dmg|pkg|app|plist|xcodeproj|pbxproj|lock|log|env|conf|cfg|ini|csv)$"#,
        options: [.caseInsensitive]
    )

    private static let ipv6OrMacRegex = try! NSRegularExpression(
        pattern: #"^[0-9a-fA-F:]{12,}$"#
    )

    private static let camelOrLowerWordRegex = try! NSRegularExpression(
        pattern: #"[A-Z][a-z]{3,}|[a-z]{4,}"#
    )

    private enum ASCIICharClass: Equatable {
        case lower
        case upper
        case digit
        case symbol
    }

    public static func looksSensitive(_ item: ClipboardItem) -> Bool {
        switch item.kind {
        case .image:
            return false
        case .text, .link:
            guard let raw = item.text ?? item.urlString, !raw.isEmpty else { return false }
            return looksSensitive(text: raw)
        }
    }

    public static func looksSensitive(text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if structuredSecretPatterns.contains(where: { $0.firstMatch(in: text, options: [], range: range) != nil }) {
            return true
        }
        if keyValueSecretRegex.firstMatch(in: text, options: [], range: range) != nil {
            return true
        }
        if credentialURLRegex.firstMatch(in: text, options: [], range: range) != nil {
            return true
        }
        return looksLikeHighEntropySecretToken(text)
    }

    /// 自动推断无空格的随机密码与高熵密钥（如 12+ 位自动生成密码、Apple 强密码、API Key、Webhook Secret、32+ 位十六进制密钥等），
    /// 同时排除 scoped npm 包名、路径、域名、代码标识符等常见非敏感技术文本。
    private static func looksLikeHighEntropySecretToken(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = trimmed.utf8.count
        guard length >= 12,
              length <= 512,
              !trimmed.contains(where: \.isWhitespace),
              trimmed.allSatisfy({ ch in
                  guard let ascii = ch.asciiValue else { return false }
                  return (0x21...0x7E).contains(ascii)
              }) else {
            return false
        }

        var cachedWordCoverage: Double?
        func wordCoverage() -> Double {
            if let cached = cachedWordCoverage {
                return cached
            }
            let value = wordLikeCoverage(trimmed)
            cachedWordCoverage = value
            return value
        }

        if looksLikeNonSecretToken(trimmed, wordCoverage: wordCoverage) {
            return false
        }

        // 32 位以上纯十六进制串（常见哈希密钥 / Secret Key），排除全 0 或低熵重复串
        if matches(pureHexRegex, in: trimmed) {
            return shannonEntropy(trimmed) >= 3.0
        }

        var hasLower = false
        var hasUpper = false
        var hasDigit = false
        var hasSymbol = false
        for ch in trimmed {
            switch asciiCharClass(ch) {
            case .lower: hasLower = true
            case .upper: hasUpper = true
            case .digit: hasDigit = true
            case .symbol: hasSymbol = true
            }
        }
        let classCount = [hasLower, hasUpper, hasDigit, hasSymbol].filter { $0 }.count

        // Apple Keychain / Safari 自动生成的分段随机强密码（含 CVC 可拼读风格如 bavfep-3kyjxo-gyvMot）
        if matches(appleStrongPasswordRegex, in: trimmed) {
            let alnumClassCount = [hasLower, hasUpper, hasDigit].filter { $0 }.count
            if alnumClassCount >= 3 {
                let body = trimmed.replacingOccurrences(of: "-", with: "")
                if shannonEntropy(body) >= 3.3 {
                    return true
                }
            }
        }

        // 明显由可读英文单词 / 驼峰标识组成的文本不是随机密码
        let coverage = wordCoverage()
        if coverage >= 0.40 {
            return false
        }

        // 12–23 位：典型自动生成密码区间（需高字符集多样性 + 长度归一化熵 + 字符类别交错切换）
        if length < 24 {
            guard classCount >= 3 else { return false }
            if classCount == 3 && !hasDigit {
                // 3 类字符时必须包含数字，避免纯驼峰单词加单个标点被误判
                return false
            }
            guard coverage < 0.35 else { return false }
            let entropy = shannonEntropy(trimmed)
            let normalizedEntropy = entropy / log2(Double(length))
            let transitionRate = classTransitionRatio(trimmed)
            if classCount == 4 {
                return entropy >= 3.15
                    && normalizedEntropy >= 0.84
                    && transitionRate >= 0.38
            } else {
                return entropy >= 3.25
                    && normalizedEntropy >= 0.86
                    && transitionRate >= 0.38
            }
        }

        // 24 位及以上：长随机令牌 / Base64 / 自定义 API Secret
        if classCount >= 3 {
            return shannonEntropy(trimmed) >= 3.6
        }
        if classCount == 2 {
            // 仅「字母 + 符号」而无数字且无大小写混合的串大概率是路径、包名或短语，而非密钥
            if hasSymbol && !hasDigit {
                return false
            }
            guard coverage < 0.30 else { return false }
            let entropy = shannonEntropy(trimmed)
            guard entropy >= 3.7 else { return false }
            return classTransitionRatio(trimmed) >= 0.25
        }
        return false
    }

    private static func looksLikeNonSecretToken(_ token: String, wordCoverage: () -> Double) -> Bool {
        if token.hasPrefix("/")
            || token.hasPrefix("~/")
            || token.hasPrefix("./")
            || token.hasPrefix("../")
            || token.hasPrefix("--") {
            return true
        }

        // 排除标准 UUID（如 550e8400-e29b-41d4-a716-446655440000）
        if UUID(uuidString: token) != nil {
            return true
        }

        if nonSecretTokenPatterns.contains(where: { matches($0, in: token) }) {
            return true
        }

        // 排除 IPv6 / MAC 地址
        if token.contains(":"), matches(ipv6OrMacRegex, in: token) {
            return true
        }

        // 排除带常见扩展名的文件路径（如 Sources/ClipboardCore/SensitivePreview.swift）
        if matches(pathSafeCharsRegex, in: token), matches(commonFileExtensionRegex, in: token) {
            return true
        }

        // 排除含斜杠的相对路径 / 仓库路径（如 feature/issue-6-password-detection）
        if token.contains("/"), matches(pathSafeCharsRegex, in: token), wordCoverage() >= 0.40 {
            return true
        }

        return false
    }

    private static func matches(_ regex: NSRegularExpression, in string: String) -> Bool {
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        return regex.firstMatch(in: string, options: [], range: range) != nil
    }

    private static func asciiCharClass(_ ch: Character) -> ASCIICharClass {
        if ch.isLowercase { return .lower }
        if ch.isUppercase { return .upper }
        if ch.isNumber { return .digit }
        return .symbol
    }

    private static func classTransitionRatio(_ string: String) -> Double {
        let count = string.utf8.count
        guard count >= 2 else { return 0 }
        var previous: ASCIICharClass?
        var transitions = 0
        for ch in string {
            let current = asciiCharClass(ch)
            if let previous, current != previous {
                transitions += 1
            }
            previous = current
        }
        return Double(transitions) / Double(count - 1)
    }

    /// 估算字符串中「可读英文词段」的覆盖率（0.0 ~ 1.0），用于区分人类可读标识符与随机密码。
    private static func wordLikeCoverage(_ string: String) -> Double {
        let totalLength = string.utf8.count
        guard totalLength > 0 else { return 0 }
        var covered = 0
        let parts = string.split { !$0.isLetter && !$0.isNumber }

        for partSub in parts {
            let part = String(partSub)
            // 由分隔符切分出的独立全大写词（如 RELEASE、INSTALL）
            if part.utf8.count >= 4,
               part.allSatisfy({ ("A"..."Z").contains($0) }),
               isPronounceableLetters(part) {
                covered += part.utf8.count
                continue
            }

            let nsRange = NSRange(part.startIndex..<part.endIndex, in: part)
            for match in camelOrLowerWordRegex.matches(in: part, options: [], range: nsRange) {
                guard let range = Range(match.range, in: part) else { continue }
                let token = String(part[range])
                if isPronounceableLetters(token) {
                    covered += token.utf8.count
                }
            }
        }
        return Double(covered) / Double(totalLength)
    }

    private static func isPronounceableLetters(_ segment: String) -> Bool {
        var hasVowel = false
        var consonantRun = 0
        var vowelRun = 0
        for ch in segment.lowercased() {
            switch ch {
            case "a", "e", "i", "o", "u", "y":
                hasVowel = true
                consonantRun = 0
                vowelRun += 1
                if vowelRun >= 4 { return false }
            default:
                vowelRun = 0
                consonantRun += 1
                if consonantRun >= 4 { return false }
            }
        }
        return hasVowel
    }

    private static func shannonEntropy(_ string: String) -> Double {
        let length = string.utf8.count
        guard length > 0 else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in string { counts[ch, default: 0] += 1 }
        let total = Double(length)
        return counts.values.reduce(0.0) { partial, count in
            let p = Double(count) / total
            return partial - p * log2(p)
        }
    }

    /// 掐头去尾、隐藏中间，保留足够辨识度。
    public static func maskMiddle(_ value: String, keepPrefix: Int = 4, keepSuffix: Int = 4) -> String {
        let chars = Array(value)
        if chars.count <= 8 {
            return "••••••"
        }
        let headCount = min(keepPrefix, max(2, chars.count / 4))
        let tailCount = min(keepSuffix, max(2, chars.count / 4))
        if headCount + tailCount >= chars.count {
            return String(chars.prefix(2)) + "••••••" + String(chars.suffix(2))
        }
        let head = String(chars.prefix(headCount))
        let tail = String(chars.suffix(tailCount))
        return "\(head)••••••\(tail)"
    }

    /// 针对疑似敏感文本生成掐头去尾的脱敏预览。
    public static func redactSensitivePreview(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. PEM 私钥：仅保留头标识
        if let startRange = singleLine.range(of: "-----BEGIN "),
           let endRange = singleLine.range(of: "PRIVATE KEY-----", range: startRange.upperBound..<singleLine.endIndex) {
            return "\(singleLine[startRange.lowerBound..<endRange.upperBound]) ••••••"
        }

        // 2. 含密码连接串：仅打码密码段
        let nsRange = NSRange(singleLine.startIndex..<singleLine.endIndex, in: singleLine)
        if credentialURLRegex.firstMatch(in: singleLine, options: [], range: nsRange) != nil {
            return credentialURLRegex.stringByReplacingMatches(
                in: singleLine,
                options: [],
                range: nsRange,
                withTemplate: "$1••••••$3"
            )
        }

        // 3. KEY=SECRET 赋值：保留键名，对值掐头去尾
        if let match = keyValueSecretRegex.firstMatch(in: singleLine, options: [], range: nsRange),
           let prefixRange = Range(match.range(at: 1), in: singleLine),
           let secretRange = Range(match.range(at: 2), in: singleLine),
           let suffixRange = Range(match.range(at: 3), in: singleLine) {
            let maskedValue = maskMiddle(String(singleLine[secretRange]), keepPrefix: 3, keepSuffix: 3)
            return "\(singleLine[prefixRange])\(maskedValue)\(singleLine[suffixRange])"
        }

        // 4. Bearer / Basic Token：保留方案名，对令牌掐头去尾
        let parts = singleLine.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        if parts.count == 2, ["bearer", "basic"].contains(parts[0].lowercased()) {
            return "\(parts[0]) \(maskMiddle(String(parts[1]), keepPrefix: 4, keepSuffix: 4))"
        }

        // 5. 其他长串密钥（sk-xxx、ghp_xxx、JWT、高熵随机串）：掐头去尾
        let keepHead = singleLine.hasPrefix("github_pat_") ? 11
            : (singleLine.hasPrefix("sk-") || singleLine.hasPrefix("ghp_") || singleLine.hasPrefix("gho_") ? 6 : 4)
        return maskMiddle(singleLine, keepPrefix: keepHead, keepSuffix: 4)
    }

    /// 当前条目在列表中是否处于遮罩状态。
    public static func isMasked(
        _ item: ClipboardItem,
        privacyMode: Bool,
        isRevealed: Bool
    ) -> Bool {
        !isRevealed && (privacyMode || looksSensitive(item) || item.isManuallyMasked)
    }

    /// 返回主展示文本（已根据自动敏感推断、手动遮罩与隐私模式做掐头去尾脱敏）。
    public static func maskedPrimaryText(
        for item: ClipboardItem,
        privacyMode: Bool,
        isRevealed: Bool
    ) -> String {
        if isRevealed {
            return item.primaryDisplayText
        }
        if let customTitle = item.normalizedCustomTitle {
            return customTitle
        }
        let sensitive = looksSensitive(item)
        guard privacyMode || sensitive || item.isManuallyMasked else {
            return item.primaryDisplayText
        }

        if sensitive, let raw = item.text ?? item.urlString {
            return redactSensitivePreview(raw)
        }

        switch item.kind {
        case .text:
            return maskMiddle(item.primaryDisplayText, keepPrefix: 4, keepSuffix: 3)
        case .link:
            if let urlString = item.urlString,
               let url = URL(string: urlString),
               let scheme = url.scheme,
               let host = url.host,
               !host.isEmpty {
                return "\(scheme)://\(host)/••••••"
            }
            return maskMiddle(item.primaryDisplayText, keepPrefix: 8, keepSuffix: 4)
        case .image:
            if let w = item.imageWidth, let h = item.imageHeight {
                return "已遮罩图片（\(w) × \(h)）"
            }
            return "已遮罩图片"
        }
    }

    public static func maskedSecondaryText(
        for item: ClipboardItem,
        privacyMode: Bool,
        isRevealed: Bool
    ) -> String? {
        if isRevealed {
            return item.secondaryDisplayText
        }
        let sensitive = looksSensitive(item)
        guard privacyMode || sensitive || item.isManuallyMasked else {
            return item.secondaryDisplayText
        }
        if item.kind == .image {
            return privacyMode
                ? "隐私模式已遮罩 · 按 ⌘E 临时查看"
                : "已手动遮罩 · 按 ⌘E 查看完整内容"
        }
        if sensitive {
            return "已自动隐藏中间字符 · 按 ⌘E 查看完整内容"
        }
        if item.isManuallyMasked {
            return "已手动隐藏中间字符 · 按 ⌘E 查看完整内容"
        }
        return "隐私模式已缩略 · 按 ⌘E 查看完整内容"
    }

    public static func shouldMaskImage(
        privacyMode: Bool,
        isRevealed: Bool,
        isManuallyMasked: Bool = false
    ) -> Bool {
        (privacyMode || isManuallyMasked) && !isRevealed
    }
}
