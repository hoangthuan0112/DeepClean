import Foundation

// Model AI và công cụ CLI cài qua terminal. Giống phần còn lại của Scanner: chỉ liệt kê tên thư mục/file,
// đo bằng du, hoặc hỏi chính công cụ (`ollama list`, `cargo install --list`) — không đọc nội dung file.
extension Scanner {
    var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// Liệt kê file thường (không phải thư mục, không phải symlink).
    func files(_ path: String) -> [URL] {
        ((try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? []).filter {
            let v = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return v?.isRegularFile == true && v?.isSymbolicLink != true
        }
    }
    func installed(_ ruleID: String, _ title: String, tool: String, path: String, impact: String, clean: CleanAction,
                   category: Category = .review, minimum: Int64, size: Int64? = nil) {
        var entry = ScanItem(ruleID: ruleID, title: title, tool: tool, path: path, scope: .installed, category: category, impact: impact, clean: clean)
        if let size { entry.size = size; presized.insert(entry.id) }
        add(entry, minimum: minimum)
    }
    func official(_ bin: String?, _ arguments: String, missing: String) -> CleanAction {
        bin.map { .init(kind: .official, command: shellQuote($0) + " " + arguments) } ?? .init(kind: .unavailable, command: missing)
    }

    /* ------------------------------------------------------------ */
    /* Model AI                                                      */
    /* ------------------------------------------------------------ */
    func collectAIModels() throws {
        try Task.checkCancellation()
        collectOllama()
        collectLMStudio()
        collectGPT4All()
        collectHuggingFace()
    }

    func collectOllama() {
        let models = environment["OLLAMA_MODELS"] ?? config.home.path + "/.ollama/models"
        guard directory(URL(fileURLWithPath: models)) else { return }
        let bin = config.tools.which("ollama")
        let listed = bin.flatMap { config.tools.output($0, ["list"]) }.map(Self.parseOllamaList) ?? []
        var found = 0
        for model in listed {
            let manifest = Self.ollamaManifestPath(models: models, name: model.name)
            guard let bin, exists(manifest) else { continue }
            found += 1
            installed("ollama-model", "\(model.name) (Ollama)", tool: "ollama", path: manifest,
                      impact: localized("Model AI tải bằng `ollama pull` / `ollama run`. `ollama rm` gỡ model và tự xóa các lớp (blob) không còn model nào dùng — các model cùng họ có thể dùng chung lớp nên dung lượng giải phóng có thể nhỏ hơn con số này. Ứng dụng Ollama phải đang chạy khi dọn. Muốn dùng lại thì `ollama pull \(model.name)`."),
                      clean: .init(kind: .official, command: shellQuote(bin) + " rm " + shellQuote(model.name)),
                      minimum: 50 * mebibyte, size: model.bytes)
        }
        if found == 0 {
            // Không liệt kê được từng model: báo cả thư mục, không tự xóa.
            installed("ollama-models", "Ollama models", tool: "ollama", path: models,
                      impact: localized("Toàn bộ model AI của Ollama. Gỡ từng model bằng `ollama list` rồi `ollama rm <tên>` — không xóa thẳng thư mục vì Ollama quản lý blob dùng chung giữa các model."),
                      clean: .init(kind: .unavailable, command: bin == nil
                                   ? localized("Không tìm thấy lệnh ollama. Mở Ollama.app hoặc cài CLI, rồi quét lại để liệt kê từng model.")
                                   : localized("Ollama chưa chạy nên không liệt kê được model. Mở ứng dụng Ollama rồi quét lại.")),
                      minimum: 50 * mebibyte)
        }
    }

    /// Đọc output của `ollama list`: `NAME  ID  SIZE  MODIFIED`. Ollama dùng đơn vị thập phân (1 GB = 10^9 B).
    static func parseOllamaList(_ output: String) -> [(name: String, bytes: Int64)] {
        let units: [String: Double] = ["B": 1, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
        let pattern = try! NSRegularExpression(pattern: #"^(\S+)\s+([0-9a-f]{6,})\s+([0-9.]+)\s*(B|KB|MB|GB|TB)\b"#)
        return output.split(separator: "\n").compactMap { raw in
            let line = String(raw)
            guard let m = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let name = Range(m.range(at: 1), in: line), let number = Range(m.range(at: 3), in: line), let unit = Range(m.range(at: 4), in: line),
                  let value = Double(line[number]), let scale = units[String(line[unit])] else { return nil }
            return (String(line[name]), Int64(value * scale))
        }
    }

    /// `gemma3:4b` → `manifests/registry.ollama.ai/library/gemma3/4b`; `hf.co/org/repo:q4` → `manifests/hf.co/org/repo/q4`.
    static func ollamaManifestPath(models: String, name: String) -> String {
        var base = name, tag = "latest"
        if let colon = name.lastIndex(of: ":"), !name[colon...].contains("/") {
            base = String(name[..<colon]); tag = String(name[name.index(after: colon)...])
        }
        var parts = base.split(separator: "/").map(String.init)
        let host = parts.count >= 2 && parts[0].contains(".") ? parts.removeFirst() : "registry.ollama.ai"
        if parts.count == 1 { parts.insert("library", at: 0) }
        return ([models, "manifests", host] + parts + [tag]).joined(separator: "/")
    }

    func collectLMStudio() {
        let roots = [config.home.path + "/.lmstudio/models", config.home.path + "/.cache/lm-studio/models"]
        for root in roots {
            for publisher in subdirs(root) {
                for model in subdirs(publisher.path) {
                    let name = publisher.lastPathComponent + "/" + model.lastPathComponent
                    installed("lmstudio-model", "\(name) (LM Studio)", tool: "lm-studio", path: model.path,
                              impact: localized("Model AI tải trong LM Studio. Xóa thư mục tương đương nút Delete trong My Models; muốn dùng lại phải tải lại. Hãy unload model hoặc đóng LM Studio trước khi dọn. LM Studio không có lệnh CLI để gỡ model nên script xóa thư mục."),
                              clean: .init(kind: .manual, command: "rm -rf -- " + shellQuote(model.path)), minimum: 50 * mebibyte)
                }
            }
        }
    }

    func collectGPT4All() {
        let root = config.home.path + "/Library/Application Support/nomic.ai/GPT4All"
        for file in files(root) where ["gguf", "bin"].contains(file.pathExtension.lowercased()) {
            installed("gpt4all-model", "\(file.lastPathComponent) (GPT4All)", tool: "gpt4all", path: file.path,
                      impact: localized("File model AI tải trong GPT4All. Xóa file tương đương xóa model trong mục Models của GPT4All; muốn dùng lại phải tải lại. Đóng GPT4All trước khi dọn."),
                      clean: .init(kind: .manual, command: "rm -f -- " + shellQuote(file.path)), minimum: 50 * mebibyte)
        }
    }

    /// Tách cache Hugging Face theo từng repo (model MLX của mlx-community cũng nằm ở đây).
    func collectHuggingFace() {
        let hfHome = environment["HF_HOME"] ?? config.home.path + "/.cache/huggingface"
        let hub = environment["HF_HUB_CACHE"] ?? hfHome + "/hub"
        let kinds = ["models--": "model", "datasets--": "dataset", "spaces--": "space"]
        var found = 0
        for repo in subdirs(hub) {
            let folder = repo.lastPathComponent
            guard let (prefix, kind) = kinds.first(where: { folder.hasPrefix($0.key) }) else { continue }
            let id = folder.dropFirst(prefix.count).replacingOccurrences(of: "--", with: "/")
            let isMLX = id.lowercased().hasPrefix("mlx-community/") || id.lowercased().contains("mlx")
            found += 1
            let what = kind == "model" ? "Model" : localized("Dữ liệu"), mlx = isMLX ? localized(" (dùng với mlx-lm / mlx-vlm)") : ""
            installed("hf-repo", "\(id) (\(isMLX ? "MLX" : "Hugging Face") \(kind))", tool: isMLX ? "mlx" : "huggingface", path: repo.path,
                      impact: localized("\(what) tải về cache Hugging Face\(mlx). Xóa thư mục repo là cách Hugging Face hướng dẫn để dọn cache; lần sau code gọi tới `\(id)` sẽ tải lại. Token đăng nhập (`~/.cache/huggingface/token`) không bị đụng tới."),
                      clean: .init(kind: .manual, command: "rm -rf -- " + shellQuote(repo.path)), minimum: 20 * mebibyte)
        }
        // Đã tách theo repo thì bỏ mục "cả thư mục" để tránh chọn trùng và xóa nhầm token.
        if found > 0 { candidates = candidates.filter { $0.value.ruleID != "huggingface" } }
    }

    /* ------------------------------------------------------------ */
    /* Công cụ CLI cài qua terminal                                  */
    /* ------------------------------------------------------------ */
    func collectToolInstalls() throws {
        try Task.checkCancellation()
        let home = config.home.path
        let tools = config.tools

        // pipx
        let pipx = tools.which("pipx")
        for root in [home + "/.local/pipx/venvs", home + "/.local/share/pipx/venvs"] {
            for venv in subdirs(root) {
                let name = venv.lastPathComponent
                installed("pipx-package", "\(name) (pipx)", tool: "pipx", path: venv.path,
                          impact: localized("CLI Python cài bằng `pipx install \(name)`. Gỡ thì lệnh này không còn trong terminal."),
                          clean: official(pipx, "uninstall " + shellQuote(name), missing: localized("Cần pipx để gỡ: pipx uninstall \(name)")), minimum: 30 * mebibyte)
            }
        }

        // uv tool
        let uv = tools.which("uv")
        for tool in subdirs(home + "/.local/share/uv/tools") {
            let name = tool.lastPathComponent
            installed("uv-tool", "\(name) (uv tool)", tool: "uv", path: tool.path,
                      impact: localized("CLI Python cài bằng `uv tool install \(name)`. Gỡ thì lệnh này không còn trong terminal."),
                      clean: official(uv, "tool uninstall " + shellQuote(name), missing: localized("Cần uv để gỡ: uv tool uninstall \(name)")), minimum: 30 * mebibyte)
        }

        // cargo install — hỏi cargo crate nào sở hữu binary nào.
        if let cargo = tools.which("cargo"), let list = tools.output(cargo, ["install", "--list"]) {
            for crate in Self.parseCargoInstallList(list) {
                let bins = crate.binaries.map { home + "/.cargo/bin/" + $0 }.filter(exists)
                guard let first = bins.first else { continue }
                let size = bins.reduce(Int64(0)) { $0 + ((try? Self.measure($1))??.bytes ?? 0) }
                installed("cargo-install", "\(crate.name) (cargo install)", tool: "cargo", path: first,
                          impact: localized("Binary Rust cài bằng `cargo install \(crate.name)`: \(crate.binaries.joined(separator: ", "))."),
                          clean: .init(kind: .official, command: shellQuote(cargo) + " uninstall " + shellQuote(crate.name)), minimum: 20 * mebibyte, size: size)
            }
        }

        // go install — Go không có lệnh gỡ, xóa binary là cách gỡ.
        let gobin = environment["GOBIN"] ?? (environment["GOPATH"].map { $0 + "/bin" } ?? home + "/go/bin")
        for file in files(gobin) {
            installed("go-install", "\(file.lastPathComponent) (go install)", tool: "go", path: file.path,
                      impact: localized("Binary cài bằng `go install`. Go không có lệnh gỡ — xóa file này là cách gỡ chuẩn."),
                      clean: .init(kind: .manual, command: "rm -f -- " + shellQuote(file.path)), minimum: 20 * mebibyte)
        }

        // pnpm add -g — node_modules toàn cục chứa symlink trỏ vào .pnpm; đo thư mục thật.
        let pnpm = tools.which("pnpm")
        for store in subdirs(home + "/Library/pnpm/global") {
            for (name, path) in globalPackages(store.path + "/node_modules", followLinks: true) {
                installed("pnpm-global", "\(name) (pnpm -g)", tool: "pnpm", path: path,
                          impact: localized("Gói CLI cài bằng `pnpm add -g \(name)`. Gỡ thì lệnh của gói không còn trong terminal."),
                          clean: official(pnpm, "remove -g " + shellQuote(name), missing: localized("Cần pnpm để gỡ: pnpm remove -g \(name)")), minimum: 30 * mebibyte)
            }
        }

        // bun add -g — chỉ lấy gói cấp cao nhất do bun liệt kê (node_modules còn chứa dependency).
        if let bun = tools.which("bun"), let tree = tools.output(bun, ["pm", "ls", "-g"]) {
            let root = home + "/.bun/install/global/node_modules"
            for name in Self.parseBunTopLevel(tree) where directory(URL(fileURLWithPath: root + "/" + name)) {
                installed("bun-global", "\(name) (bun -g)", tool: "bun", path: root + "/" + name,
                          impact: localized("Gói CLI cài bằng `bun add -g \(name)`. Gỡ thì lệnh của gói không còn trong terminal."),
                          clean: .init(kind: .official, command: shellQuote(bun) + " remove -g " + shellQuote(name)), minimum: 30 * mebibyte)
            }
        }

        // conda env
        for base in ["miniconda3", "anaconda3", "miniforge3", "mambaforge", ".conda"].map({ home + "/" + $0 }) {
            let conda = fm.isExecutableFile(atPath: base + "/bin/conda") ? base + "/bin/conda" : tools.which("conda")
            for env in subdirs(base + "/envs") {
                let name = env.lastPathComponent
                installed("conda-env", "\(name) (conda env)", tool: "conda", path: env.path,
                          impact: localized("Môi trường conda `\(name)` cùng mọi gói trong đó. Dự án dùng môi trường này sẽ phải tạo lại (`conda env create`)."),
                          clean: official(conda, "env remove -n " + shellQuote(name) + " -y", missing: localized("Cần conda để gỡ: conda env remove -n \(name)")), minimum: 50 * mebibyte)
            }
        }
    }

    /// Gói toàn cục trong một node_modules (kể cả gói có scope @org/name).
    func globalPackages(_ root: String, followLinks: Bool) -> [(String, String)] {
        var result: [(String, String)] = []
        let entries = (try? fm.contentsOfDirectory(atPath: root)) ?? []
        for entry in entries where !entry.hasPrefix(".") {
            let path = root + "/" + entry
            if entry.hasPrefix("@") {
                for sub in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where !sub.hasPrefix(".") {
                    result.append((entry + "/" + sub, followLinks ? physicalPath(path + "/" + sub) : path + "/" + sub))
                }
            } else {
                result.append((entry, followLinks ? physicalPath(path) : path))
            }
        }
        return result.filter { directory(URL(fileURLWithPath: $0.1)) }
    }

    /// `cargo install --list`: dòng `ripgrep v14.1.0:` rồi các dòng thụt lề là tên binary.
    static func parseCargoInstallList(_ output: String) -> [(name: String, binaries: [String])] {
        var crates: [(name: String, binaries: [String])] = []
        for raw in output.split(separator: "\n") {
            let line = String(raw)
            if line.first?.isWhitespace == true {
                let bin = line.trimmingCharacters(in: .whitespaces)
                if !bin.isEmpty, !crates.isEmpty { crates[crates.count - 1].binaries.append(bin) }
            } else if line.hasSuffix(":"), let name = line.split(separator: " ").first {
                crates.append((String(name), []))
            }
        }
        return crates
    }

    /// `bun pm ls -g`: lấy các dòng cấp đầu `├── name@1.2.3` / `└── @scope/name@1.2.3`.
    static func parseBunTopLevel(_ output: String) -> [String] {
        output.split(separator: "\n").compactMap { raw in
            let line = String(raw)
            guard line.hasPrefix("├── ") || line.hasPrefix("└── ") else { return nil }
            let spec = line.dropFirst(4)
            guard let at = spec.dropFirst().lastIndex(of: "@") else { return String(spec) }
            return String(spec[..<at])
        }
    }

    /* ------------------------------------------------------------ */
    /* Thư mục ẩn lớn chưa có quy tắc                                 */
    /* ------------------------------------------------------------ */
    static var knownDataFolders: [String: (title: String, impact: String, guide: String)] { [
        ".gemini": ("Gemini CLI", localized("Dữ liệu của Gemini CLI: lịch sử, checkpoint, cấu hình và đăng nhập. Xóa sẽ mất lịch sử và phải đăng nhập lại."), localized("npm uninstall -g @google/gemini-cli   # hoặc: brew uninstall gemini-cli")),
        ".codex": ("Codex CLI", localized("Dữ liệu của OpenAI Codex CLI: phiên làm việc (sessions), log, cấu hình và đăng nhập. Xóa sẽ mất lịch sử các phiên."), localized("npm uninstall -g @openai/codex   # hoặc: brew uninstall codex")),
        ".claude": ("Claude Code", localized("Cấu hình, lịch sử hội thoại, bộ nhớ và plugin của Claude Code. Không nên xóa khi còn dùng Claude Code."), localized("Gỡ Claude Code theo cách đã cài (npm uninstall -g @anthropic-ai/claude-code hoặc trình cài native)")),
        "claude": (localized("Claude Code (bản cài native)"), localized("Các phiên bản Claude Code do trình cài native tải về. Đừng xóa khi còn dùng lệnh `claude`."), localized("Gỡ Claude Code theo hướng dẫn chính thức của Anthropic")),
        "cursor-agent": ("Cursor CLI", localized("Bản cài của Cursor Agent CLI."), localized("Gỡ theo hướng dẫn của Cursor (xóa ~/.local/bin/cursor-agent và thư mục này)")),
        ".cursor": ("Cursor", localized("Extension và dữ liệu của Cursor editor."), localized("Gỡ extension trong Cursor, hoặc gỡ ứng dụng Cursor")),
        ".antigravity": ("Google Antigravity", localized("Dữ liệu và extension của Google Antigravity."), localized("Gỡ trong ứng dụng Antigravity hoặc gỡ ứng dụng")),
        ".antigravity-ide": ("Google Antigravity IDE", localized("Dữ liệu và extension của Google Antigravity IDE."), localized("Gỡ trong ứng dụng Antigravity hoặc gỡ ứng dụng")),
        ".vscode": ("VS Code extensions", localized("Extension đã cài cho VS Code."), localized("Gỡ extension trong VS Code (Extensions › Uninstall) hoặc: code --uninstall-extension <id>")),
        ".docker": ("Docker CLI", localized("Cấu hình và plugin của Docker CLI. Image/container nằm trong Docker Desktop, không ở đây."), localized("docker system df   # rồi: docker system prune")),
        ".colima": ("Colima VM", localized("Máy ảo và container data của Colima."), localized("colima delete   # hoặc: docker system prune")),
        ".lima": ("Lima VM", localized("Máy ảo Linux của Lima."), localized("limactl list   # rồi: limactl delete <tên>")),
        ".rbenv": ("rbenv (Ruby)", localized("Các phiên bản Ruby đã cài qua rbenv."), localized("rbenv versions   # rồi: rbenv uninstall <phiên-bản>")),
        ".volta": ("Volta (Node)", localized("Các phiên bản Node và gói CLI cài qua Volta."), localized("Gỡ từng tool bằng volta uninstall hoặc xóa thư mục nếu không còn dùng Volta")),
        "mise": ("mise / rtx", localized("Các runtime (Node, Python, Go...) cài qua mise."), localized("mise ls   # rồi: mise uninstall <tool>@<version>")),
    ] }

    /// Thư mục ẩn trong home (và ~/.local/share/*) lớn mà chưa có quy tắc: chỉ báo + hướng dẫn, không cho chọn xóa.
    func collectUnknownLarge() throws {
        try Task.checkCancellation()
        let home = config.home.path
        let ruleRoots = catalog.global.flatMap { $0.paths ?? [] }
        let handled = Set([home + "/.Trash", home + "/.cache", home + "/.local", home + "/.nvm", home + "/.pyenv", home + "/.ollama", home + "/.lmstudio",
                           home + "/.cargo", home + "/.rustup", home + "/.bun", home + "/.conda", home + "/.local/share/pipx", home + "/.local/share/uv"])
        var dirs = subdirs(home).filter { $0.lastPathComponent.hasPrefix(".") }
        dirs += subdirs(home + "/.local/share")
        for dir in dirs {
            let path = dir.path
            if handled.contains(path) { continue }
            // Có quy tắc hoặc mục đã tìm thấy bên trong / chứa nó: đã được xử lý chi tiết hơn.
            let inner = ruleRoots + candidates.values.map(\.path)
            if inner.contains(where: { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }) { continue }
            let hint = Self.knownDataFolders[dir.lastPathComponent]
            installed("unknown-data", hint.map { "\($0.title) — \(displayPath(path, home: home))" } ?? displayPath(path, home: home), tool: hint == nil ? localized("chưa rõ") : "cli",
                      path: path,
                      impact: localized("\(hint?.impact ?? localized("Thư mục ẩn lớn chưa có quy tắc riêng — thường do một công cụ CLI tạo ra (dữ liệu, cache, bản cài).")) App không tự xóa thư mục này; hãy gỡ bằng công cụ đã tạo ra nó."),
                      clean: .init(kind: .guide, command: hint?.guide ?? localized("Tìm công cụ đã tạo thư mục này rồi gỡ bằng lệnh uninstall của nó")),
                      minimum: 200 * mebibyte)
        }
    }
}
