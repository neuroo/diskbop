//
//  ToolLocations.swift
//  DiskBopCore
//

import Foundation

/// Exact folder names and path components. A match is a storage estimate,
/// never a reason to discard the whole folder.
enum ToolLocations {
    typealias Kind = ToolStorage.Kind

    struct Match {
        let tool: String
        let kind: Kind
        let split: Bool
        let home: Bool

        init(_ tool: String, _ kind: Kind, split: Bool = false, home: Bool = false) {
            self.tool = tool
            self.kind = kind
            self.split = split
            self.home = home
        }
    }

    /// The same dot directory in a repository can contain project instructions.
    /// Only known app locations can contribute maintenance candidates.
    static let folders = [
        ".codex": "Codex", ".claude": "Claude", ".cursor": "Cursor",
        ".windsurf": "Windsurf", ".codeium": "Windsurf", ".gemini": "Gemini CLI",
        ".copilot": "GitHub Copilot", ".opencode": "OpenCode", ".aider": "Aider",
        ".cline": "Cline", ".roo": "Roo Code", ".continue": "Continue",
        ".kiro": "Kiro", ".trae": "Trae", ".amp": "Amp", ".goose": "Goose",
        ".qwen": "Qwen Code", ".pi": "Pi", ".factory": "Droid", ".augment": "Augment",
        ".ollama": "Ollama", ".lmstudio": "LM Studio", ".antigravity": "Antigravity",
        ".openclaw": "OpenClaw", ".agents": "Agent instructions", ".mcp": "MCP servers",
        ".cursor-server": "Cursor", ".windsurf-server": "Windsurf", ".kiro-server": "Kiro",
        ".claude-code-router": "Claude Code Router", ".claude-mem": "Claude",
        ".mcp-auth": "MCP servers", ".codex-home": "Codex", ".amazonq": "Amazon Q",
        ".crush": "Crush", ".kilocode": "Kilo Code", ".hermes": "Hermes",
        ".claude-worktrees": "Claude", ".claude-code": "Claude", ".claude-server": "Claude",
        ".openai": "OpenAI", ".junie": "Junie", ".trae-cn": "Trae", ".tabnine": "Tabnine",
        ".factory-droid": "Droid", ".agent": "Agent instructions", ".codex-worktrees": "Codex",
        ".antigravity-server": "Antigravity", ".gemini-cli": "Gemini CLI", ".kilo": "Kilo Code",
        ".qoder": "Qoder", ".qoderwork": "Qoder", ".copilot-cli": "GitHub Copilot",
        ".aichat": "AIChat", ".codexbar": "CodexBar", ".cody": "Cody", ".mistral": "Mistral",
        ".vibe": "Mistral Vibe", ".zed": "Zed", ".kiroide": "Kiro", ".tabby-client": "Tabby",
        ".supermaven": "Supermaven", ".llama": "llama.cpp", ".jan": "Jan", ".cline-server": "Cline",
        ".repomix": "Repomix", ".cline-dev": "Cline", ".kilo-code": "Kilo Code",
        ".claude-desktop": "Claude", ".claude-squad": "Claude Squad", ".cody-agent": "Cody",
        ".specify": "Spec Kit", ".agent-os": "Agent OS", ".codebuddy": "CodeBuddy",
        ".mcp-remote": "MCP servers", ".claude-flow": "Claude Flow", ".cursor-tutor": "Cursor",
        ".openhands-agent": "OpenHands", ".gemini-code-assist": "Gemini CLI", ".withpi": "Pi",
        ".sweep": "Sweep", ".tabby": "Tabby", ".devin": "Devin", ".aider-desk-agent": "Aider",
        ".open-interpreter": "Open Interpreter", ".open-webui": "Open WebUI", ".continue-server": "Continue",
        ".openhands": "OpenHands", ".aider-desk": "Aider", ".gptme": "gptme", ".claude-mcp": "Claude",
    ]

    static let files = [
        "AGENTS.md": "Agent instructions", "AGENTS.override.md": "Agent instructions",
        "CLAUDE.md": "Claude", "CLAUDE.local.md": "Claude", ".claude.json": "Claude",
        "GEMINI.md": "Gemini CLI", ".cursorrules": "Cursor", ".cursorignore": "Cursor",
        ".windsurfrules": "Windsurf", ".clinerules": "Cline", ".rooignore": "Roo Code",
        ".roorules": "Roo Code", ".aider.conf.yml": "Aider", ".aider.chat.history.md": "Aider",
        ".aider.input.history": "Aider", ".mcp.json": "MCP servers", "opencode.json": "OpenCode",
        "opencode.jsonc": "OpenCode", "aider.conf.yml": "Aider",
        ".mcp.yml": "MCP servers", ".claude.json.backup": "Claude",
        ".codexignore": "Codex", ".windsurfignore": "Windsurf", ".kilocoderules": "Kilo Code",
        ".aiderignore": "Aider", ".clineignore": "Cline", ".codeiumignore": "Windsurf",
        ".cursorindexingignore": "Cursor", "QWEN.md": "Qwen Code", "AMP.md": "Amp",
        ".goosehints": "Goose", "CONVENTIONS.md.aider": "Aider",
        "AIDER.md": "Aider", "CODY.md": "Cody", "KILO.md": "Kilo Code", "JUNIE.md": "Junie",
        ".copilotignore": "GitHub Copilot", ".geminiignore": "Gemini CLI", "CODEX.md": "Codex",
        ".claudeignore": "Claude", "opencode.local.json": "OpenCode", ".windsurfrules.md": "Windsurf",
    ]

    static let apps = [
        "Codex": "Codex", "com.openai.codex": "Codex", "Claude": "Claude",
        "com.anthropic.claudefordesktop": "Claude", "com.openai.chat": "ChatGPT",
        "ChatGPT": "ChatGPT", "Cursor": "Cursor", "com.todesktop.230313mzl4w4u92": "Cursor",
        "Windsurf": "Windsurf", "com.exafunction.windsurf": "Windsurf",
        "Antigravity": "Antigravity", "Kiro": "Kiro", "Trae": "Trae",
        "com.google.antigravity": "Antigravity", "com.google.antigravity.ide": "Antigravity",
        "com.exafunction.windsurf-next": "Windsurf", "Cursor Nightly": "Cursor",
        "Windsurf - Next": "Windsurf", "com.lmstudio.app": "LM Studio",
        "ai.perplexity.mac": "Perplexity", "CherryStudio": "Cherry Studio",
        "com.openai.atlas": "ChatGPT Atlas", "com.ollama": "Ollama",
        "Ollama": "Ollama", "com.electron.ollama": "Ollama",
        "LM Studio": "LM Studio", "GitHub Copilot": "GitHub Copilot",
        "com.github.CopilotForXcode": "GitHub Copilot", "OpenCode": "OpenCode",
        "ai.opencode.desktop": "OpenCode", "Zed": "Zed", "dev.zed.Zed": "Zed",
        "Claude Code": "Claude", "ChatGPT Atlas": "ChatGPT Atlas", "CodexBar": "CodexBar",
        "Mistral Vibe": "Mistral Vibe", "Copilot for Xcode": "GitHub Copilot", "Cline": "Cline",
        "Chatbox": "Chatbox", "Msty": "Msty", "Perplexity": "Perplexity", "Gemini": "Gemini",
        "Goose": "Goose", "com.anthropic.claude": "Claude",
        "Antigravity IDE": "Antigravity", "Copilot": "GitHub Copilot", "TabNine": "Tabnine",
        "Codeium": "Windsurf", "Qoder": "Qoder", "Jan": "Jan", "GPT4All": "GPT4All",
    ]

    static let unixApps = [
        "codex": "Codex", "claude": "Claude", "claude-code": "Claude",
        "gh-copilot": "GitHub Copilot", "opencode": "OpenCode", "goose": "Goose",
        "github-copilot": "GitHub Copilot",
        "gemini": "Gemini CLI", "amp": "Amp", "aider": "Aider", "crush": "Crush",
        "huggingface": "Hugging Face", "lm-studio": "LM Studio", "ollama": "Ollama",
        "mcp-remote": "MCP servers", "openclaw": "OpenClaw", "zed": "Zed",
        "claude-cli-nodejs": "Claude", "ccusage": "ccusage", "codex-cli": "Codex",
        "copilot": "GitHub Copilot", "qwen": "Qwen Code", "pi-coding-agent": "Pi",
        "lmstudio": "LM Studio", "llama.cpp": "llama.cpp", "aichat": "AIChat", "tabby": "Tabby",
        "claude-code-router": "Claude Code Router", "mistral-vibe": "Mistral Vibe", "continue": "Continue",
        "gemini-cli": "Gemini CLI", "openhands": "OpenHands", "jan": "Jan", "tabnine": "Tabnine",
    ]

    static let extensions = [
        "github.copilot": "GitHub Copilot", "github.copilot-chat": "GitHub Copilot",
        "saoudrizwan.claude-dev": "Cline", "rooveterinaryinc.roo-cline": "Roo Code",
        "anthropic.claude-code": "Claude", "openai.chatgpt": "Codex",
        "continue.continue": "Continue", "kilocode.kilo-code": "Kilo Code",
        "google.geminicodeassist": "Gemini CLI", "codeium.codeium": "Windsurf",
        "amazonwebservices.amazon-q-vscode": "Amazon Q", "sourcegraph.cody-ai": "Cody",
        "tabnine.tabnine-vscode": "Tabnine", "supermaven.supermaven": "Supermaven",
        "google.gemini-code-assist": "Gemini CLI", "github.copilot-labs": "GitHub Copilot",
        "sourcegraph.amp": "Amp", "augment.vscode-augment": "Augment",
    ]

    private static let maintenanceRoots: Set<String> = [
        ".codex", ".claude", ".cursor", ".windsurf", ".gemini", ".copilot", ".opencode",
        ".ollama", ".lmstudio", ".kiro", ".cline", ".continue", ".roo", ".goose", ".antigravity",
    ]

    static let modelCaches = [
        "torch": "PyTorch", "whisper": "Whisper", "llama.cpp": "llama.cpp", "huggingface": "Hugging Face",
        "transformers": "Hugging Face", "mlc_llm": "MLC LLM", "lm-studio": "LM Studio",
        "lmstudio": "LM Studio", "ollama": "Ollama", "mlx": "MLX", "modelscope": "ModelScope",
    ]

    /// If someone chose the data folder itself (or a subdirectory), identify
    /// its owner once. A nested repo inside a worktree belongs to the worktree.
    static func scope(_ root: String, home: String) -> Match? {
        var path = ""
        let parts = root.split(separator: "/")
        for (offset, part) in parts.enumerated() {
            path += "/" + part
            guard let match = match(path, home: home, isDirectory: true) else { continue }
            if offset == parts.count - 1 { return match }
            if match.tool == "Gemini CLI", parts[offset + 1] == "antigravity" {
                if parts.count == offset + 2 { return Match("Antigravity", .other, split: true) }
                let kind = category(String(parts[offset + 2]), in: Match("Antigravity", .other))
                return Match("Antigravity", kind)
            }
            let kind = match.split ? category(String(parts[offset + 1]), in: match) : match.kind
            let below = parts.dropFirst(offset + (match.split ? 2 : 1))
            let blocked = below.contains { isProtectedFolder(String($0)) }
            return Match(match.tool, kind, home: match.home && !blocked)
        }
        return nil
    }

    static func match(_ path: String, home: String, isDirectory: Bool) -> Match? {
        let name = String(path.split(separator: "/").last ?? "")
        let parent = String(path.dropLast(name.count + 1))
        if let match = installation(name, parent: parent, directory: isDirectory) { return match }
        if let match = project(name, parent: parent, directory: isDirectory) { return match }
        if !isDirectory, parent == home, name == ".claude.json" { return Match("Claude", .settings) }
        if !isDirectory, name.lowercased().hasSuffix(".gguf") || name.lowercased().hasSuffix(".safetensors") {
            return Match("Local models", .models)
        }
        if let tool = files[name], !isDirectory || name == ".clinerules" { return Match(tool, .project) }
        guard isDirectory else { return nil }
        if let tool = folders[name] {
            if name.hasSuffix("-worktrees") { return Match(tool, .work) }
            let personal = parent == home
            let knownHome = personal && maintenanceRoots.contains(name)
            return Match(tool, personal ? .other : .project, split: true, home: knownHome)
        }
        if name.hasPrefix(".aider.tags.cache.") { return Match("Aider", .cache) }
        if parent.hasSuffix("/Library/Developer/Xcode/CodingAssistant") {
            let agents = ["ClaudeAgentConfig": "Claude", "codex": "Codex", "gemini": "Gemini CLI"]
            return Match(agents[name] ?? apps[name] ?? "Xcode AI", .other, split: true)
        }
        if parent.hasSuffix("/globalStorage") || parent.hasSuffix("/extensions") {
            return editorExtension(name, versioned: parent.hasSuffix("/extensions"))
        }
        return library(name, parent: parent, home: home) ?? unix(name, parent: parent, home: home)
    }

    private static let npmPackages = [
        "@openai/codex": "Codex", "@anthropic-ai/claude-code": "Claude",
        "@google/gemini-cli": "Gemini CLI", "@github/copilot": "GitHub Copilot",
        "@sourcegraph/amp": "Amp", "@qwen-code/qwen-code": "Qwen Code",
    ]

    private static func installation(_ name: String, parent: String, directory: Bool) -> Match? {
        if !directory {
            guard name.hasSuffix(".plist"), parent.hasSuffix("/Library/Preferences"),
                  let tool = apps[String(name.dropLast(6))] else { return nil }
            return Match(tool, .settings)
        }
        if name.hasSuffix(".app"), parent.hasSuffix("/Applications"),
           let tool = apps[String(name.dropLast(4))] {
            return Match(tool, .installation)
        }
        if parent.hasSuffix("/Caskroom") || parent.hasSuffix("/Cellar") {
            if let tool = unixApps[name] { return Match(tool, .installation) }
        }
        if parent.hasSuffix("/node_modules"), name == "opencode-ai" {
            return Match("OpenCode", .installation)
        }
        if let scope = parent.split(separator: "/").last, scope.first == "@",
           parent.hasSuffix("/node_modules/" + scope),
           let tool = npmPackages[String(scope) + "/" + name] {
            return Match(tool, .installation)
        }
        return nil
    }

    private static let githubFolders = ["agents", "prompts", "instructions", "skills", "chatmodes"]
    private static let chats = ["chatSessions", "chatEditingSessions", "emptyWindowChatSessions"]

    private static func project(_ name: String, parent: String, directory: Bool) -> Match? {
        if parent.hasSuffix("/.github"),
           directory ? githubFolders.contains(name) : name == "copilot-instructions.md" {
            return Match("GitHub Copilot", .project)
        }
        if name == "mcp.json", parent.hasSuffix("/.vscode") { return Match("MCP servers", .project) }
        if directory, chats.contains(name),
           parent.contains("/Library/Application Support/Code/User/")
            || parent.contains("/Library/Application Support/Code - Insiders/User/") {
            return Match("VS Code Chat", .history)
        }
        return nil
    }

    private static func editorExtension(_ name: String, versioned: Bool) -> Match? {
        let lower = name.lowercased()
        if let tool = extensions[lower] {
            return Match(tool, versioned ? .extensions : .other)
        }
        guard versioned else { return nil }
        for (identifier, tool) in extensions where lower.hasPrefix(identifier + "-") {
            if lower.dropFirst(identifier.count + 1).first?.isNumber == true {
                return Match(tool, .extensions)
            }
        }
        return nil
    }

    private static func library(_ name: String, parent: String, home: String) -> Match? {
        if parent.hasSuffix("/Library/Caches"), let model = modelCaches[name] {
            return Match(model, .models, split: true)
        }
        guard let tool = apps[name] else { return nil }
        switch parent {
        case _ where parent.hasSuffix("/Library/Application Support"):
            return Match(tool, .other, split: true, home: parent == home + "/Library/Application Support")
        case _ where parent.hasSuffix("/Library/Caches"):
            return Match(tool, .cache, home: parent == home + "/Library/Caches")
        case _ where parent.hasSuffix("/Library/Logs"):
            return Match(tool, .logs, home: parent == home + "/Library/Logs")
        case _ where parent.hasSuffix("/Library/Containers"), _ where parent.hasSuffix("/Library/WebKit"),
             _ where parent.hasSuffix("/Library/HTTPStorages"):
            return Match(tool, .other)
        default:
            return nil
        }
    }

    private static func unix(_ name: String, parent: String, home: String) -> Match? {
        if parent.hasSuffix("/.cache"), let model = modelCaches[name] {
            return Match(model, .models, split: true)
        }
        guard let tool = unixApps[name] else { return nil }
        if parent.hasSuffix("/.cache") {
            if name == "claude-cli-nodejs" { return Match(tool, .other, split: true) }
            return Match(tool, .cache, home: parent == home + "/.cache")
        }
        for tail in ["/.config", "/.local/share", "/.local/state"] where parent.hasSuffix(tail) {
            return Match(tool, .other, split: true, home: tail != "/.config" && parent == home + tail)
        }
        return nil
    }
}

extension ToolLocations {
    static func category(_ name: String, in match: Match) -> Kind {
        switch name {
        case "worktrees", "worktree", "workspaces", "local-agent-mode-sessions", "environments": return .work
        case "tmp" where match.tool == "Gemini CLI": return .history
        case "sessions", "archived_sessions", "projects", "conversations", "chats", "session-state",
             "session-store.db", "checkpoints", "threads", "agent-transcripts", "chatSessions",
             "history.jsonl", "history", "transcripts", "shell_snapshots", "session_index.jsonl":
            return .history
        case "automations", "brain", "recordings", "session-env", "debug-logs-archive",
             "memories", "memories_v2", "memory", "plans", "tasks", "file-history", "backups",
             "paste-cache", "image-cache", "uploads", "artifacts", "generated_images",
             "visualizations", "attachments", "screenshots", "notes", "downloads": return .personal
        case "models", "hub", "blobs", "manifests", "repositories", "datasets", "snapshots": return .models
        case "plugins", "extensions", "skills", "commands", "agents", "rules", "hooks", "versions",
             "vendor_imports", "marketplaces", "mcp-servers", "bundles", "rulesets", "prompts":
            return .extensions
        case "vm_bundles", "claude-code-vm", "runtimes", "virtual-machines", "claude-code",
             "vm-bundles", "vm-bundle", "sandboxes", "sandbox", "executables": return .runtime
        case "log", "logs", "Logs", "debug", "child-logs": return .logs
        case "xet" where match.tool == "Hugging Face": return .cache
        case "cache", ".cache", "Cache", "Caches", "Code Cache", "GPUCache", "DawnGraphiteCache",
             "DawnWebGPUCache", "ShaderCache", "GrShaderCache", "CachedExtensionVSIXs": return .cache
        default: return stateKind(name, fallback: match.kind)
        }
    }

    private static func stateKind(_ name: String, fallback: Kind) -> Kind {
        switch name {
        case "config.toml", "config.json", "settings.json", "settings.local.json", "auth.json",
             "credentials.json", "Preferences", "Secure Preferences", "config", "settings",
             "mcp.json", "mcp_config.json", "policies", "auth", "oauth_creds.json", "keybindings.json":
            return .settings
        case "Local Storage", "Session Storage", "IndexedDB", "Cookies", "User", "databases",
             "storage", "Service Worker", "Network", "tokens", "state": return .state
        default:
            if [".db", ".db-wal", ".db-shm", ".sqlite", ".sqlite-wal", ".sqlite-shm"]
                .contains(where: { name.hasSuffix($0) }) { return .state }
            return fallback
        }
    }

    static func isProtectedFolder(_ name: String) -> Bool {
        if name.hasPrefix(".") { return true }
        let lower = name.lowercased()
        if ["cache_data", "cache", "caches", "code cache", "gpucache", "log", "logs", "debug"]
            .contains(lower) { return false }
        let kind = category(lower, in: Match("", .other))
        if kind != .other { return true }
        switch lower {
        case "auth", "credentials", "profiles", "settings", "secrets", "local storage", "indexeddb",
             "databases", "database", "session storage", "storage", "config", "tokens", "recovery",
             "user data", "cookies", "preferences", "keychain", "workspace", "repository", "data store":
            return true
        default:
            return folders[name] != nil
        }
    }

    /// Avoid building paths and allocating Strings for ordinary filenames.
    static let candidates: Set<String> = {
        var names = Set(folders.keys).union(files.keys).union(apps.keys).union(unixApps.keys)
        names.formUnion(["copilot-instructions.md", "mcp.json", "CodingAssistant"])
        names.formUnion(apps.keys.map { $0 + ".app" })
        names.formUnion(apps.keys.map { $0 + ".plist" })
        names.formUnion(npmPackages.keys.compactMap { $0.split(separator: "/").last.map(String.init) })
        names.insert("opencode-ai")
        names.formUnion(modelCaches.keys)
        names.formUnion(StorageBoundary.excluded)
        names.formUnion(githubFolders)
        names.formUnion(chats)
        names.formUnion(["extensions", "globalStorage"])
        return names
    }()
}
