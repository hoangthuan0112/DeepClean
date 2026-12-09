import XCTest
@testable import DeepCleanCore

/// Model AI và công cụ CLI cài qua terminal. Mọi CLI đều là bản giả để test không phụ thuộc máy.
final class InstalledToolsTests: XCTestCase {
    var root: URL!
    var home: String { root.path }
    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("deep-clean-installed-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: physicalPath(root.path))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func file(_ suffix: String, bytes: Int = 4096) throws {
        let url = root.appendingPathComponent(suffix)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }
    func tools(_ bins: [String: String] = [:], outputs: [String: String] = [:]) -> ToolEnvironment {
        ToolEnvironment(which: { bins[$0] }, output: { path, args in outputs[([path] + args).joined(separator: " ")] })
    }
    func scan(_ tools: ToolEnvironment) throws -> ScanResult {
        try Scanner(configuration: .init(home: root, roots: [], includeGlobal: true, minimumBytes: 0,
                                         nvmDirectory: home + "/.nvm", tools: tools, installedMinimumBytes: 0)).scan()
    }
    func items(_ result: ScanResult, _ rule: String) -> [ScanItem] { result.items.filter { $0.ruleID == rule }.sorted { $0.path < $1.path } }

    // MARK: Cache trình duyệt và app AI

    func testBrowserAndAIAppCachesExcludeProfilesAndCookies() throws {
        try file("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/f")
        try file("Library/Caches/Google/AndroidStudio2024.1/caches/f")
        try file("Library/Caches/Firefox/Profiles/abc.default/cache2/f")
        try file("Library/Application Support/Google/Chrome/Default/Cookies")
        try file("Library/Application Support/Claude/Cache/Cache_Data/f")
        try file("Library/Application Support/Claude/claude_desktop_config.json")
        try file(".codex/cache/remote_plugin_catalog/f")
        try file(".codex/sessions/s.jsonl")
        let result = try scan(tools())
        XCTAssertEqual(items(result, "chrome-cache").map(\.path), [home + "/Library/Caches/Google/Chrome"])
        XCTAssertEqual(items(result, "google-android-studio").map(\.path), [home + "/Library/Caches/Google/AndroidStudio2024.1"])
        XCTAssertEqual(items(result, "firefox-cache").map(\.path), [home + "/Library/Caches/Firefox"])
        XCTAssertEqual(items(result, "claude-desktop-cache").map(\.path), [home + "/Library/Application Support/Claude/Cache"])
        XCTAssertEqual(items(result, "codex-cli-cache").map(\.path), [home + "/.codex/cache"])
        // Không mục nào xóa được lại chứa hồ sơ, cookie, cấu hình hay phiên làm việc.
        for protected in ["/Library/Application Support/Google", "/Library/Application Support/Claude/claude_desktop_config.json", "/.codex/sessions"] {
            XCTAssertFalse(result.items.filter(\.selectable).contains { (home + protected).hasPrefix($0.path + "/") || $0.path == home + protected || $0.path.hasPrefix(home + protected + "/") }, protected)
        }
    }

    func testFigmaSplitsCurrentProfileCacheFromOldProfiles() throws {
        let profiles = "Library/Application Support/Figma/DesktopProfile"
        try file(profiles + "/v9/IndexedDB/f")
        try file(profiles + "/v42/Cache/f")
        try file(profiles + "/v43/Cache/f")
        try file(profiles + "/v43/Code Cache/f")
        try file(profiles + "/v43/IndexedDB/f")
        let result = try scan(tools())
        // Bản số lớn nhất (v43) là bản đang dùng: chỉ lấy cache, giữ IndexedDB và đăng nhập.
        XCTAssertEqual(items(result, "figma-cache").map(\.path), [home + "/" + profiles + "/v43/Cache", home + "/" + profiles + "/v43/Code Cache"])
        // So theo số, không theo chữ: v9 cũ hơn v43.
        XCTAssertEqual(items(result, "figma-old-profiles").map(\.path), [home + "/" + profiles + "/v42", home + "/" + profiles + "/v9"])
    }

    func testInstallerLeftoversAndDeepScanOfTmp() throws {
        try file("Library/Caches/com.example.App.ShipIt/update.zip")
        try file("Library/Caches/com.example.AppShipItNot/f")
        try file("Library/Caches/com.example.Sparkled/org.sparkle-project.Sparkle/PersistentDownloads/f")
        try file("Library/Application Support/Google/GoogleUpdater/crx_cache/f")
        try file("tmp/com.example.App.ShipIt.Ab12Cd/update.app/f")
        try file("tmp/unrelated/f")
        func scan(deep: Bool) throws -> ScanResult {
            try Scanner(configuration: .init(home: root, roots: [], includeGlobal: true, minimumBytes: 0, nvmDirectory: home + "/.nvm", tools: tools(),
                                             installedMinimumBytes: 0, temporaryDirectory: home + "/tmp/", deepScan: deep)).scan()
        }
        // Mặc định không quét ngoài home.
        XCTAssertTrue(items(try scan(deep: false), "tmp-shipit").isEmpty)
        let result = try scan(deep: true)
        XCTAssertEqual(items(result, "updater-shipit").map(\.path), [home + "/Library/Caches/com.example.App.ShipIt"])
        XCTAssertEqual(items(result, "updater-sparkle").map(\.path), [home + "/Library/Caches/com.example.Sparkled/org.sparkle-project.Sparkle"])
        XCTAssertEqual(items(result, "google-updater-cache").map(\.clean.kind), [.manual])
        let tmp = items(result, "tmp-shipit")
        XCTAssertEqual(tmp.map(\.path), [home + "/tmp/com.example.App.ShipIt.Ab12Cd"])
        XCTAssertEqual(tmp.map(\.clean.kind), [.manual])
    }

    // MARK: Ollama

    func testParsesOllamaListWithDecimalUnits() {
        let out = """
        NAME                         ID              SIZE      MODIFIED
        gemma3:4b                    a2af6cc3eb7f    3.3 GB    2 weeks ago
        nomic-embed-text:latest      0a109f422b47    274 MB    3 days ago
        hf.co/org/Repo-GGUF:Q4_K_M   6c7c4ed3e9b4    4.9 GB    5 minutes ago
        """
        let models = Scanner.parseOllamaList(out)
        XCTAssertEqual(models.map(\.name), ["gemma3:4b", "nomic-embed-text:latest", "hf.co/org/Repo-GGUF:Q4_K_M"])
        XCTAssertEqual(models.map(\.bytes), [3_300_000_000, 274_000_000, 4_900_000_000])
    }

    func testOllamaManifestPaths() {
        let m = "/m"
        XCTAssertEqual(Scanner.ollamaManifestPath(models: m, name: "gemma3:4b"), "/m/manifests/registry.ollama.ai/library/gemma3/4b")
        XCTAssertEqual(Scanner.ollamaManifestPath(models: m, name: "gemma3"), "/m/manifests/registry.ollama.ai/library/gemma3/latest")
        XCTAssertEqual(Scanner.ollamaManifestPath(models: m, name: "user/model:7b"), "/m/manifests/registry.ollama.ai/user/model/7b")
        XCTAssertEqual(Scanner.ollamaManifestPath(models: m, name: "hf.co/org/repo:Q4"), "/m/manifests/hf.co/org/repo/Q4")
    }

    func testOllamaModelsAreListedOneByOneWithOfficialRemove() throws {
        try file(".ollama/models/manifests/registry.ollama.ai/library/gemma3/4b")
        try file(".ollama/models/blobs/sha256-aaaa", bytes: 1_000_000)
        let list = "NAME         ID              SIZE      MODIFIED\ngemma3:4b    a2af6cc3eb7f    3.3 GB    2 weeks ago\nghost:1b     bbbbbbbbbbbb    1.0 GB    1 day ago"
        let result = try scan(tools(["ollama": "/fake/ollama"], outputs: ["/fake/ollama list": list]))
        let models = items(result, "ollama-model")
        // "ghost" không có manifest trên đĩa nên không được liệt kê.
        XCTAssertEqual(models.map(\.title), ["gemma3:4b (Ollama)"])
        XCTAssertEqual(models.first?.size, 3_300_000_000)
        XCTAssertEqual(models.first?.clean, .init(kind: .official, command: "'/fake/ollama' rm 'gemma3:4b'"))
        XCTAssertTrue(models.first?.selectable == true)
        XCTAssertTrue(items(result, "ollama-models").isEmpty)
    }

    func testOllamaNotRunningReportsWholeFolderWithoutDeleting() throws {
        try file(".ollama/models/blobs/sha256-aaaa", bytes: 1_000_000)
        let result = try scan(tools(["ollama": "/fake/ollama"]))   // `ollama list` lỗi: server chưa chạy
        let whole = try XCTUnwrap(items(result, "ollama-models").first)
        XCTAssertEqual(whole.clean.kind, .unavailable)
        XCTAssertTrue(whole.clean.command.contains("Ollama chưa chạy"))
        XCTAssertFalse(whole.selectable)
    }

    // MARK: LM Studio, GPT4All, Hugging Face / MLX

    func testLMStudioModelsPerRepository() throws {
        try file(".lmstudio/models/lmstudio-community/gemma-3-4b-it-GGUF/model.gguf")
        try file(".cache/lm-studio/models/bartowski/Qwen-GGUF/q4.gguf")
        let result = try scan(tools())
        XCTAssertEqual(items(result, "lmstudio-model").map(\.title), ["bartowski/Qwen-GGUF (LM Studio)", "lmstudio-community/gemma-3-4b-it-GGUF (LM Studio)"])
        XCTAssertTrue(items(result, "lmstudio-model").allSatisfy { $0.clean.kind == .manual })
        // ~/.cache/lm-studio không bị báo trùng thành "cache chưa có quy tắc".
        XCTAssertFalse(result.items.contains { $0.ruleID == "xdg-cache" && $0.path.hasSuffix("/lm-studio") })
    }

    func testGPT4AllModelFiles() throws {
        try file("Library/Application Support/nomic.ai/GPT4All/Llama-3.2-3B.Q4_0.gguf")
        try file("Library/Application Support/nomic.ai/GPT4All/settings.ini")
        let result = try scan(tools())
        XCTAssertEqual(items(result, "gpt4all-model").map(\.title), ["Llama-3.2-3B.Q4_0.gguf (GPT4All)"])
    }

    func testHuggingFaceCacheIsSplitPerRepositoryAndMLXIsLabelled() throws {
        try file(".cache/huggingface/hub/models--mlx-community--gemma-3-4b-it-4bit/blobs/a")
        try file(".cache/huggingface/hub/models--google--gemma-3-4b-it/blobs/b")
        try file(".cache/huggingface/hub/datasets--squad/blobs/c")
        try file(".cache/huggingface/token", bytes: 40)
        let result = try scan(tools())
        let repos = items(result, "hf-repo")
        XCTAssertEqual(repos.map(\.title).sorted(), ["google/gemma-3-4b-it (Hugging Face model)", "mlx-community/gemma-3-4b-it-4bit (MLX model)", "squad (Hugging Face dataset)"])
        XCTAssertEqual(repos.first { $0.title.contains("MLX") }?.tool, "mlx")
        // Không còn mục "cả thư mục huggingface" (có token đăng nhập bên trong).
        XCTAssertTrue(items(result, "huggingface").isEmpty)
        XCTAssertFalse(result.items.contains { $0.path.hasSuffix("/token") })
    }

    // MARK: Công cụ CLI

    func testPipxAndUvToolsUseOfficialUninstall() throws {
        try file(".local/pipx/venvs/mlx-lm/bin/python")
        try file(".local/share/uv/tools/ruff/bin/ruff")
        let result = try scan(tools(["pipx": "/fake/pipx", "uv": "/fake/uv"]))
        XCTAssertEqual(items(result, "pipx-package").first?.clean.command, "'/fake/pipx' uninstall 'mlx-lm'")
        XCTAssertEqual(items(result, "uv-tool").first?.clean.command, "'/fake/uv' tool uninstall 'ruff'")
    }

    func testPipxWithoutCliIsNotSelectable() throws {
        try file(".local/pipx/venvs/httpie/bin/http")
        let item = try XCTUnwrap(items(try scan(tools()), "pipx-package").first)
        XCTAssertEqual(item.clean.kind, .unavailable)
        XCTAssertFalse(item.selectable)
    }

    func testCargoInstallMapsCrateToBinaries() throws {
        XCTAssertEqual(Scanner.parseCargoInstallList("ripgrep v14.1.0:\n    rg\ncargo-edit v0.12.0:\n    cargo-add\n    cargo-rm").map(\.name), ["ripgrep", "cargo-edit"])
        try file(".cargo/bin/rg", bytes: 8192)
        let result = try scan(tools(["cargo": "/fake/cargo"], outputs: ["/fake/cargo install --list": "ripgrep v14.1.0:\n    rg"]))
        let item = try XCTUnwrap(items(result, "cargo-install").first)
        XCTAssertEqual(item.path, home + "/.cargo/bin/rg")
        XCTAssertEqual(item.clean.command, "'/fake/cargo' uninstall 'ripgrep'")
        XCTAssertGreaterThan(item.size, 0)
    }

    func testGoInstallBinariesAreRemovedAsFiles() throws {
        try file("go/bin/gopls")
        let item = try XCTUnwrap(items(try scan(tools()), "go-install").first)
        XCTAssertEqual(item.clean.kind, .manual)
        XCTAssertEqual(item.title, "gopls (go install)")
    }

    func testPnpmGlobalFollowsSymlinkIntoStore() throws {
        try file("Library/pnpm/global/5/node_modules/.pnpm/vercel@39/node_modules/vercel/index.js")
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/pnpm/global/5/node_modules/vercel",
                                                   withDestinationPath: home + "/Library/pnpm/global/5/node_modules/.pnpm/vercel@39/node_modules/vercel")
        let item = try XCTUnwrap(items(try scan(tools(["pnpm": "/fake/pnpm"])), "pnpm-global").first)
        XCTAssertEqual(item.title, "vercel (pnpm -g)")
        XCTAssertEqual(item.path, home + "/Library/pnpm/global/5/node_modules/.pnpm/vercel@39/node_modules/vercel")
        XCTAssertNoThrow(try CleanupPlan(items: [item], home: home))   // đường dẫn thật, không phải symlink
    }

    func testBunGlobalUsesTopLevelPackagesOnly() throws {
        XCTAssertEqual(Scanner.parseBunTopLevel("/x/global node_modules (3)\n├── @anthropic-ai/sdk@1.0.0\n└── typescript@5.6.0"), ["@anthropic-ai/sdk", "typescript"])
        try file(".bun/install/global/node_modules/typescript/index.js")
        try file(".bun/install/global/node_modules/dep-of-typescript/index.js")
        let result = try scan(tools(["bun": "/fake/bun"], outputs: ["/fake/bun pm ls -g": "/x (1)\n└── typescript@5.6.0"]))
        XCTAssertEqual(items(result, "bun-global").map(\.title), ["typescript (bun -g)"])
    }

    func testCondaEnvUsesBundledConda() throws {
        try file("miniconda3/envs/mlx/lib/python")
        try file("miniconda3/bin/conda")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/miniconda3/bin/conda")
        let item = try XCTUnwrap(items(try scan(tools()), "conda-env").first)
        XCTAssertEqual(item.clean.command, shellQuote(home + "/miniconda3/bin/conda") + " env remove -n 'mlx' -y")
    }

    // MARK: Thư mục ẩn chưa có quy tắc

    func testLargeUnknownHiddenFoldersAreGuideOnly() throws {
        try file(".gemini/tmp/checkpoint")
        try file(".mystery-tool/data")
        try file(".npm/_cacache/index")       // có quy tắc bên trong → không báo là "chưa rõ"
        let result = try scan(tools())
        let unknown = items(result, "unknown-data")
        XCTAssertEqual(unknown.map(\.path), [home + "/.gemini", home + "/.mystery-tool"])
        XCTAssertTrue(unknown.allSatisfy { $0.clean.kind == .guide && !$0.selectable })
        XCTAssertTrue(unknown[0].title.hasPrefix("Gemini CLI"))
        XCTAssertTrue(unknown[0].clean.command.contains("npm uninstall -g @google/gemini-cli"))
        XCTAssertThrowsError(try CleanupPlan(items: unknown, home: home))   // không thể đưa vào script
    }

    // MARK: Cache chưa có quy tắc, lịch sử phiên AI, thư mục tạm hệ thống

    func testUnknownCachesAreFoundByLocationAndStructure() throws {
        try file("Library/Application Support/Chatty/Code Cache/js/f")
        try file("Library/Application Support/Chatty/Cache.noindex/Cache_Data/f")
        try file("Library/Application Support/Chatty/Cache/photo-saved-by-the-app.jpg") // "Cache" do app tự dùng, không phải của Chromium
        try file("Library/Application Support/Chatty/Local Storage/leveldb/f")
        try file("Library/Application Support/Notes/Cache/f") // không phải app Chromium
        try file("Library/Application Support/Claude/Code Cache/f")
        try file("Library/Caches/org.example.unknown/f")
        try file("Library/Caches/com.apple.Safari.SafeBrowsing/f")
        try file("Library/Caches/pnpm/metadata/f")
        try file("Library/Containers/org.example.boxed/Data/Library/Caches/f")
        try file("Library/Containers/org.example.boxed/Data/Documents/f")
        try file("var/T/keep")
        try file("var/C/clang/ModuleCache/f")
        try file("var/C/org.example.other/f")
        try file("var/X/org.example.app.code_sign_clone/f")
        func scan(deep: Bool) throws -> ScanResult {
            try Scanner(configuration: .init(home: root, roots: [], includeGlobal: true, minimumBytes: 0, nvmDirectory: home + "/.nvm", tools: tools(),
                                             installedMinimumBytes: 0, temporaryDirectory: home + "/var/T/", deepScan: deep)).scan()
        }
        let normal = try scan(deep: false)
        XCTAssertEqual(items(normal, "chromium-cache").map(\.path), [home + "/Library/Application Support/Chatty/Cache.noindex", home + "/Library/Application Support/Chatty/Code Cache"])
        XCTAssertEqual(items(normal, "library-cache").map(\.path), [home + "/Library/Caches/org.example.unknown"])
        XCTAssertEqual(items(normal, "pnpm-metadata").map(\.path), [home + "/Library/Caches/pnpm"])
        XCTAssertEqual(items(normal, "claude-desktop-cache").map(\.path), [home + "/Library/Application Support/Claude/Code Cache"])
        for rule in ["sandbox-cache", "clang-module-cache", "code-sign-clone"] { XCTAssertTrue(items(normal, rule).isEmpty, rule) }
        let deep = try scan(deep: true)
        XCTAssertEqual(items(deep, "sandbox-cache").map(\.path), [home + "/Library/Containers/org.example.boxed/Data/Library/Caches"])
        XCTAssertEqual(items(deep, "clang-module-cache").map(\.path), [home + "/var/C/clang"])
        XCTAssertEqual(items(deep, "code-sign-clone").map(\.path), [home + "/var/X/org.example.app.code_sign_clone"])
        // Script dọn chấp nhận C và X cạnh $TMPDIR, nhưng không chấp nhận chỗ khác ngoài home.
        let plan = try CleanupPlan(items: items(deep, "clang-module-cache") + items(deep, "code-sign-clone"), home: home + "/Library", temporaryDirectory: home + "/var/T/")
        XCTAssertEqual(plan.items.count, 2)
        var stray = try XCTUnwrap(items(deep, "clang-module-cache").first)
        stray.path = home + "/var/Z/clang"
        XCTAssertThrowsError(try CleanupPlan(items: [stray], home: home + "/Library", temporaryDirectory: home + "/var/T/"))
    }
    func testAISessionHistoryIsReportedButNeverSelectable() throws {
        let project = ".claude/projects/" + home.replacingOccurrences(of: "/", with: "-") + "-Code-app"
        try file(project + "/s.jsonl"); try file(project + "/memory/MEMORY.md")
        try file(".codex/sessions/s.jsonl")
        try file(".gemini/antigravity/conversations/c.pb")
        let result = try scan(tools())
        let claude = try XCTUnwrap(items(result, "ai-sessions-claude").first)
        XCTAssertTrue(claude.title.hasSuffix("~/Code-app"), claude.title)
        XCTAssertEqual(items(result, "ai-sessions").map(\.path), [home + "/.codex/sessions", home + "/.gemini/antigravity/conversations"])
        XCTAssertFalse((items(result, "ai-sessions") + [claude]).contains(where: \.selectable))
        XCTAssertTrue((items(result, "ai-sessions") + [claude]).allSatisfy { $0.permanentLoss && $0.category == .review })
        XCTAssertTrue(items(result, "unknown-data").filter { $0.path.hasSuffix("/.claude") || $0.path.hasSuffix("/.gemini") }.isEmpty)
    }
}
