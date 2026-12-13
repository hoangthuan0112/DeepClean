import Foundation

// Cache không có quy tắc riêng: nhận diện theo vị trí và cấu trúc thư mục thay vì theo tên từng ứng dụng.
extension Scanner {
    /// Thư mục cache mà mọi app Electron/Chromium đặt trong thư mục dữ liệu của nó.
    static let chromiumCacheNames = ["Cache", "Cache.noindex", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs",
                                     "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache", "Service Worker/CacheStorage"]
    /// Đường dẫn đã có mục hoặc quy tắc: trùng, nằm trong, hoặc chứa nó.
    func covered(_ path: String) -> Bool {
        let known = catalog.global.flatMap { $0.paths ?? [] } + candidates.values.map(\.path)
        return known.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
    }
    func permanent(_ item: ScanItem) -> ScanItem { var item = item; item.permanent = true; return item }
    func manual(_ path: String) -> CleanAction { .init(kind: .manual, command: "rm -rf -- " + shellQuote(path)) }

    func collectOtherCaches() throws {
        try Task.checkCancellation()
        let library = config.home.path + "/Library"
        // Cache của app Electron/Chromium: nhận ra nhờ có "Code Cache" hoặc "GPUCache".
        for app in subdirs(library + "/Application Support") where !app.lastPathComponent.hasPrefix("com.apple.") {
            guard has(app.path, ["Code Cache", "GPUCache"]) else { continue }
            for name in Self.chromiumCacheNames {
                let path = app.path + "/" + name
                guard directory(URL(fileURLWithPath: path)), !covered(path) else { continue }
                // "Cache" là tên quá chung: chỉ nhận khi đúng là cache HTTP của Chromium, không phải nơi app tự lưu tệp.
                if name.hasPrefix("Cache"), !name.hasPrefix("Cached"), !has(path, ["Cache_Data", "index"]) { continue }
                add(.init(ruleID: "chromium-cache", title: "\(app.lastPathComponent) — \(name)", tool: "cache", path: path, scope: .global, category: .safe,
                          impact: localized("Cache trình duyệt nhúng của \(app.lastPathComponent). Ứng dụng tạo lại khi mở. Nên thoát ứng dụng trước; không ảnh hưởng tài khoản hay dữ liệu."),
                          clean: manual(path)), minimum: 20 * mebibyte)
            }
        }
        // ~/Library/Caches: theo định nghĩa là dữ liệu tạo lại được, nhưng chưa rõ app nào nên để người dùng xem.
        for dir in subdirs(library + "/Caches") where !dir.lastPathComponent.hasPrefix("com.apple.") && !covered(dir.path) {
            add(.init(ruleID: "library-cache", title: localized("Cache: \(dir.lastPathComponent)"), tool: "cache", path: dir.path, scope: .global, category: .review,
                      impact: localized("Thư mục trong ~/Library/Caches chưa có quy tắc riêng. Theo quy ước của macOS, đây là dữ liệu ứng dụng tự tạo lại được, nhưng Deep Clean chưa kiểm chứng với ứng dụng này. Nên thoát ứng dụng tương ứng trước khi xóa."),
                      clean: manual(dir.path)), minimum: 50 * mebibyte)
        }
        guard config.deepScan else { return }
        // Cache của app sandbox. macOS có thể hỏi quyền "truy cập dữ liệu của ứng dụng khác" nên chỉ quét chuyên sâu.
        for container in subdirs(library + "/Containers") where !container.lastPathComponent.hasPrefix("com.apple.") {
            let path = container.path + "/Data/Library/Caches"
            guard directory(URL(fileURLWithPath: path)), !covered(path) else { continue }
            add(.init(ruleID: "sandbox-cache", title: localized("Cache sandbox: \(container.lastPathComponent)"), tool: "cache", path: path, scope: .global, category: .review,
                      impact: localized("Cache của ứng dụng sandbox \(container.lastPathComponent). Theo quy ước của macOS, đây là dữ liệu ứng dụng tự tạo lại được, nhưng Deep Clean chưa kiểm chứng với ứng dụng này. Nên thoát ứng dụng trước khi xóa."),
                      clean: manual(path)), minimum: 50 * mebibyte)
        }
        // Thư mục cache (C) và bản sao chữ ký (X) của người dùng, nằm cạnh $TMPDIR trong /var/folders.
        let temp = userTemporaryDirectory(config.temporaryDirectory ?? NSTemporaryDirectory())
        guard (temp as NSString).lastPathComponent == "T" else { return }
        let base = (temp as NSString).deletingLastPathComponent
        let clang = base + "/C/clang"
        if directory(URL(fileURLWithPath: clang)) {
            add(.init(ruleID: "clang-module-cache", title: "Clang module cache", tool: "xcode", path: clang, scope: .global, category: .safe,
                      impact: localized("Module đã biên dịch sẵn của clang/Xcode. Lần build sau tạo lại, chậm hơn một chút."), clean: manual(clang)), minimum: 20 * mebibyte)
        }
        for dir in subdirs(base + "/X") where dir.lastPathComponent.hasSuffix(".code_sign_clone") {
            let owner = String(dir.lastPathComponent.dropLast(".code_sign_clone".count))
            add(.init(ruleID: "code-sign-clone", title: localized("Bản sao ứng dụng: \(owner)"), tool: "installer", path: dir.path, scope: .global, category: .review,
                      impact: localized("Bản sao mà \(owner) tạo ra để tự cập nhật trong lúc đang chạy; các bản cũ thường không được dọn. Phải thoát hẳn ứng dụng trước khi xóa, nếu không ứng dụng đang chạy có thể lỗi."),
                      clean: manual(dir.path)), minimum: 50 * mebibyte)
        }
    }

    /// Lịch sử phiên làm việc của các trợ lý AI. Không tái tạo được: chỉ báo dung lượng và hướng dẫn, không cho chọn xóa.
    func collectAISessions() throws {
        try Task.checkCancellation()
        let home = config.home.path
        // Mỗi thư mục dự án của Claude Code chứa cả bộ nhớ (memory/) nên không cho xóa cả thư mục.
        let prefix = home.replacingOccurrences(of: "/", with: "-") + "-"
        for dir in subdirs(home + "/.claude/projects") {
            let name = dir.lastPathComponent
            let project = name.hasPrefix(prefix) ? "~/" + name.dropFirst(prefix.count) : name
            add(permanent(.init(ruleID: "ai-sessions-claude", title: localized("Claude Code — lịch sử phiên: \(project)"), tool: "claude", path: dir.path, scope: .global, category: .review,
                      impact: localized("Bản ghi các phiên Claude Code của dự án này, kèm bộ nhớ dự án (memory/). Không tái tạo được. Deep Clean không tự xóa vì thư mục chứa cả bộ nhớ."),
                      clean: .init(kind: .guide, command: localized("Đặt \"cleanupPeriodDays\" trong ~/.claude/settings.json để Claude Code tự xóa phiên cũ, hoặc xóa từng tệp .jsonl cũ trong thư mục này")))),
                minimum: 100 * mebibyte)
        }
        let histories: [(String, String, String)] = [
            (".codex/sessions", localized("Codex — lịch sử phiên"), "codex"),
            (".gemini/antigravity/conversations", localized("Antigravity — lịch sử hội thoại"), "antigravity"),
            (".gemini/antigravity-ide/conversations", localized("Antigravity IDE — lịch sử hội thoại"), "antigravity"),
            (".gemini/antigravity/browser_recordings", localized("Antigravity — bản ghi trình duyệt"), "antigravity"),
            (".gemini/antigravity-ide/browser_recordings", localized("Antigravity IDE — bản ghi trình duyệt"), "antigravity")
        ]
        for (relative, title, tool) in histories {
            let path = home + "/" + relative
            guard directory(URL(fileURLWithPath: path)) else { continue }
            add(permanent(.init(ruleID: "ai-sessions", title: title, tool: tool, path: path, scope: .global, category: .review,
                      impact: localized("Lịch sử các phiên làm việc cũ. KHÔNG tái tạo được: xóa rồi thì không mở lại hay tiếp tục được các phiên đó. Deep Clean chỉ báo dung lượng, không tự xóa."),
                      clean: .init(kind: .guide, command: localized("Xóa các phiên cũ từ chính công cụ, hoặc tự xóa tệp cũ trong \(displayPath(path, home: home)) sau khi thoát công cụ")))), minimum: 100 * mebibyte)
        }
    }
}
