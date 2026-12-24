import Foundation

public enum CleanupError: LocalizedError {
    case unsafePath(String), noSelection, changed(String, String)
    public var errorDescription: String? {
        switch self {
        case .changed(let path, let reason): return localized("Đã dừng, chưa xóa gì: \(displayPath(path)) không còn an toàn để xóa — \(reason) Hãy quét lại.")
        case .unsafePath(let path): return localized("Từ chối đường dẫn ngoài home/$TMPDIR, symlink hoặc đường dẫn không hợp lệ: \(path)")
        case .noSelection: return localized("Chưa chọn mục có thể dọn.")
        }
    }
}
public struct CleanupPlan: Identifiable, Sendable {
    public let id: UUID
    public let items: [ScanItem]
    public let content: String
    public let steps: Int
    public let home: String
    /// $TMPDIR của người dùng: chỗ duy nhất ngoài home được xóa (mục của "Quét chuyên sâu").
    public let temporaryDirectory: String
    /// Mọi gốc ngoài home được phép xóa: $TMPDIR cùng thư mục cache (C) và bản sao chữ ký (X) cạnh nó.
    public let systemRoots: [String]
    public var total: Int64 { uniqueBytes(items) }

    public static func validate(_ path: String, home: String, mustBeInsideHome: Bool = true, extraRoots: [String] = []) throws {
        let url = URL(fileURLWithPath: path)
        let standard = path
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let roots = ([home] + extraRoots).map(physicalPath)
        guard path.hasPrefix("/"), !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), !path.contains("\n"), !path.contains("\r"),
              !mustBeInsideHome || roots.contains(where: { standard.hasPrefix($0 + "/") && standard != $0 }),
              physicalPath(url.path) == standard else { throw CleanupError.unsafePath(path) }
    }
    public init(items: [ScanItem], home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                temporaryDirectory: String = NSTemporaryDirectory()) throws {
        self.home = physicalPath(home)
        self.temporaryDirectory = userTemporaryDirectory(temporaryDirectory)
        systemRoots = Array(Set([self.temporaryDirectory] + UninstallPlan.userRoots(temporaryDirectory))).sorted()
        id = UUID()
        // Keep commands needing local node_modules before removing those dependencies,
        // and run store/brew pruning last so they reclaim space freed by earlier steps.
        let lastRules: Set<String> = ["pnpm-store", "project-pnpm-store", "brew-cache"]
        func rank(_ item: ScanItem) -> Int {
            if lastRules.contains(item.ruleID) { return 10 }
            if item.scope == .project && item.clean.kind == .official { return 0 }
            if item.scope == .project { return 1 }
            if item.scope == .installed { return 2 }
            return 3
        }
        let chosen = items.filter(\.selectable).sorted { rank($0) < rank($1) }
        guard !chosen.isEmpty else { throw CleanupError.noSelection }
        for item in chosen {
            try Self.validate(item.path, home: self.home, mustBeInsideHome: item.clean.kind == .manual, extraRoots: systemRoots)
            if let cwd = item.clean.cwd { try Self.validate(cwd, home: self.home) }
        }
        // A selected parent directory subsumes a manual child deletion.
        self.items = chosen.filter { item in
            !chosen.contains { parent in parent.id != item.id && parent.clean.kind == .manual && item.path.hasPrefix(parent.path + "/") }
        }
        var signatures = Set<String>()
        var groups: [[ScanItem]] = []
        for item in self.items {
            let sig = item.clean.kind.rawValue + "|" + (item.clean.cwd ?? "") + "|" + item.clean.command
            if signatures.insert(sig).inserted { groups.append([item]) }
            else if let i = groups.firstIndex(where: { $0[0].clean == item.clean }) { groups[i].append(item) }
        }
        steps = groups.count
        let tempRoot = self.temporaryDirectory
        let otherRoots = systemRoots.filter { $0 != tempRoot }.map { "|" + shellQuote($0) + "/?*" }.joined()
        var lines = [
            "#!/bin/bash", "# " + localized("Deep Clean — xem lại trước khi chạy. Không thể hoàn tác dữ liệu đã xóa."),
            "# " + localized("Ước tính là dữ liệu tìm thấy, không cam kết dung lượng giải phóng."),
            "set -u -o pipefail", "export HOMEBREW_NO_AUTO_UPDATE=1 CI=1",
            "export PATH=\(shellQuote(ProcessRunner.environment["PATH"] ?? "/usr/bin:/bin"))",
            "CLEAN_HOME=\(shellQuote(self.home))", "CLEAN_TMP=\(shellQuote(self.temporaryDirectory))", "OK=0; FAIL=0; SKIP=0",
            "safe_rm() {",
            "  case \"$1\" in \"$CLEAN_HOME\"/?*|\"$CLEAN_TMP\"/?*\(otherRoots)) ;; *) echo \(shellQuote(localized("Từ chối đường dẫn ngoài home/$TMPDIR"))); return 1 ;; esac",
            "  [ ! -L \"$1\" ] || { echo \(shellQuote(localized("Từ chối symlink"))); return 1; }",
            "  local parent real_parent",
            "  parent=$(/usr/bin/dirname -- \"$1\") || return 1",
            "  real_parent=$(cd -P -- \"$parent\" && pwd -P) || return 1",
            "  [ \"$parent\" = \"$real_parent\" ] || { echo \(shellQuote(localized("Đường dẫn đã thay đổi hoặc chứa symlink"))); return 1; }",
            "  /bin/rm -rf -- \"$1\"",
            "}"
        ]
        for (index, group) in groups.enumerated() {
            let item = group[0], action = item.clean
            lines.append("\nprintf '\\n%s\\n' \(shellQuote("[\(index + 1)/\(steps)] \(item.title) · \(displayPath(item.path))"))")
            lines.append("if ! { \(group.map { "[ -e \(shellQuote($0.path)) ]" }.joined(separator: " || ")); }; then")
            lines.append("  echo \(shellQuote(localized("Không còn tồn tại"))); SKIP=$((SKIP+1))")
            lines.append("else")
            if action.kind == .manual {
                if let prelude = action.prelude { lines.append("  ( \(prelude) ) >/dev/null 2>&1 || true") }
                if let check = action.guardCheck {
                    // Kiểm tra lại ngay trước khi xóa: không đạt thì bỏ qua, không xóa.
                    lines.append("  if ! ( \(check) ) </dev/null >/dev/null 2>&1; then echo \(shellQuote(localized("Không còn an toàn để xóa (đang được dùng hoặc đã thay đổi) — bỏ qua"))); SKIP=$((SKIP+1))")
                    lines.append("  elif \(group.map { "safe_rm \(shellQuote($0.path))" }.joined(separator: " && ")); then OK=$((OK+1)); else FAIL=$((FAIL+1)); fi")
                } else {
                    lines.append("  if \(group.map { "safe_rm \(shellQuote($0.path))" }.joined(separator: " && ")); then OK=$((OK+1)); else FAIL=$((FAIL+1)); fi")
                }
            } else {
                let body = action.cwd.map { "cd -P -- \(shellQuote($0)) && \(action.command)" } ?? action.command
                lines.append("  if ( \(body) ) </dev/null; then OK=$((OK+1)); else FAIL=$((FAIL+1)); fi")
            }
            lines.append("fi")
        }
        // Mỗi số là một %s của printf; câu được dịch nguyên vẹn, rồi bọc trong nháy đơn.
        let done = localized("Hoàn tất: \("%s") thành công, \("%s") lỗi, \("%s") bỏ qua")
        lines.append("printf \(shellQuote("\\n" + done + "\\n")) \"$OK\" \"$FAIL\" \"$SKIP\"")
        lines.append("[ \"$FAIL\" -eq 0 ]")
        content = lines.joined(separator: "\n") + "\n"
    }
    public func save(to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("cleanup-\(id.uuidString).sh")
        try Data(content.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }
    public func run(in directory: URL, claudeProbe: ClaudePluginCache.Probe = .system, onOutput: @escaping @Sendable (String) -> Void) throws -> CommandResult {
        for item in items {
            try Self.validate(item.path, home: home, mustBeInsideHome: item.clean.kind == .manual, extraRoots: systemRoots)
            if let cwd = item.clean.cwd { try Self.validate(cwd, home: home) }
        }
        // Kết quả quét có thể đã cũ: kiểm tra lại toàn bộ điều kiện của plugin Claude trước khi chạy.
        for item in items where ClaudePluginCache.rules.contains(item.ruleID) {
            if case .kept(let reason) = ClaudePluginCache.revalidate(item, home: home, probe: claudeProbe) {
                throw CleanupError.changed(item.path, reason)
            }
        }
        // Ổ đĩa đầy là lúc cần dọn nhất: không ghi được script hay nhật ký thì vẫn
        // chạy nội dung script trực tiếp qua `bash -c`, chỉ bỏ phần ghi nhật ký.
        let file = try? save(to: directory)
        let log: FileHandle? = file.flatMap { file in
            let logURL = file.deletingPathExtension().appendingPathExtension("log")
            guard FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
            return try? FileHandle(forWritingTo: logURL)
        }
        defer { try? log?.close() }
        let arguments = file.map { [$0.path] } ?? ["-c", content]
        let result = try ProcessRunner.run("/bin/bash", arguments, cwd: home, timeout: 3600) { chunk in
            try? log?.write(contentsOf: Data(chunk.utf8))
            onOutput(chunk)
        }
        return result
    }
}
