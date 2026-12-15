import Foundation

/// Listed in the order the app shows them: roughly how widely each is used
/// with instruction files, Claude Code first since the others follow its
/// CLAUDE.md and AGENTS.md conventions.
public enum AgentID: String, CaseIterable, Codable, Sendable, Identifiable {
    case claudeCode
    case codex
    case cursor
    case copilot
    case geminiCLI
    case openCode
    case cline
    case devin

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .openCode: "OpenCode"
        // Cursor was renamed Grok Build on 2026-11-30; its files stay under .cursor.
        case .cursor: "Grok Build"
        // Gemini CLI, Antigravity and Antigravity CLI share ~/.gemini.
        case .geminiCLI: "Gemini"
        case .copilot: "GitHub Copilot"
        // Devin Desktop (formerly Windsurf) and Devin CLI read the same files.
        case .devin: "Devin"
        case .cline: "Cline"
        }
    }
}

extension AgentID {
    /// Whether the agent has been used on this Mac: it keeps a folder in the
    /// home folder, or, for the ones that live in VS Code or Cursor, storage
    /// for its extension.
    public func isInstalled(environment env: ResolverEnvironment = .init()) -> Bool {
        let editors = ["Code", "Code - Insiders", "Cursor"].map {
            env.home.appendingPathComponent("Library/Application Support/\($0)/User/globalStorage").path + "/"
        }
        let paths: [String] = switch self {
        case .claudeCode: [env.claudeHome.path]
        case .codex: [env.codexHome.path]
        case .cursor: [env.home.appendingPathComponent(".cursor").path]
        case .copilot: [env.copilotHome.path] + editors.prefix(2).map { $0 + "github.copilot-chat" }
        case .geminiCLI: [GeminiResolver.home(env).appendingPathComponent(".gemini").path,
                          env.home.appendingPathComponent(".antigravity").path,
                          env.home.appendingPathComponent("Library/Application Support/Antigravity").path]
        case .openCode: [env.directory("XDG_CONFIG_HOME", default: ".config").path + "/opencode",
                         env.home.appendingPathComponent(".local/share/opencode").path]
        case .cline: [env.home.appendingPathComponent(".cline").path,
                      env.home.appendingPathComponent("Documents/Cline").path] + editors.map { $0 + "saoudrizwan.claude-dev" }
        case .devin: [".config/devin", ".devin", ".codeium/windsurf"].map { env.home.appendingPathComponent($0).path }
        }
        return paths.contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// Every agent, the installed ones first, each group in `allCases` order.
    public static func ordered(environment env: ResolverEnvironment = .init()) -> [AgentID] {
        let installed = allCases.filter { $0.isInstalled(environment: env) }
        return installed + allCases.filter { !installed.contains($0) }
    }
}

/// Where in the layering an instruction or memory file sits.
public enum Scope: String, Codable, Sendable, CaseIterable {
    case managed      // organization policy
    case user         // global, per user
    case project      // checked into the repository
    case local        // per user, per project, not committed
    case rule         // modular rule files (.claude/rules)
    case autoMemory   // written by the agent itself
    case extra        // pulled in by configuration (OpenCode `instructions`)
    case imported     // reached through an @import
    case bundled      // ships with the agent itself

    public var displayName: String {
        switch self {
        case .managed: "Managed"
        case .user: "Global"
        case .project: "Project"
        case .local: "Local"
        case .rule: "Rule"
        case .autoMemory: "Auto memory"
        case .extra: "Extra"
        case .imported: "Import"
        case .bundled: "Bundled"
        }
    }
}

public enum LoadTiming: Codable, Sendable, Hashable {
    /// Loaded into context when the session starts.
    case launch
    /// Loaded later, when the agent touches something that triggers it.
    case onDemand(String)
    /// Present on disk but not loaded, for the reason given.
    case skipped(String)

    public var isLoadedAtLaunch: Bool {
        if case .launch = self { return true }
        return false
    }
}

public struct ContextEntry: Identifiable, Sendable, Hashable {
    public var id: String { url.path + "#" + String(order) }
    public var agent: AgentID
    public var url: URL
    public var scope: Scope
    public var timing: LoadTiming
    /// Position in the final prompt, 0-based, among entries of this agent.
    public var order: Int
    /// Tokens that actually reach the context (after truncation).
    public var tokens: Int
    public var truncated: Bool
    public var importedBy: URL?
    public var note: String?

    public init(agent: AgentID, url: URL, scope: Scope, timing: LoadTiming, order: Int = 0,
                tokens: Int = 0, truncated: Bool = false,
                importedBy: URL? = nil, note: String? = nil) {
        self.agent = agent
        self.url = url
        self.scope = scope
        self.timing = timing
        self.order = order
        self.tokens = tokens
        self.truncated = truncated
        self.importedBy = importedBy
        self.note = note
    }
}

public struct Diagnostic: Identifiable, Sendable, Hashable {
    public enum Severity: String, Sendable, Comparable {
        case info, warning, error
        public static func < (a: Severity, b: Severity) -> Bool {
            let rank: [Severity: Int] = [.info: 0, .warning: 1, .error: 2]
            return rank[a]! < rank[b]!
        }
    }

    /// Which part of the context a note is about, so it can be shown there.
    public enum Topic: Sendable, Hashable {
        case launch, onDemand
    }

    public var id: String { severity.rawValue + message + (url?.path ?? "") }
    public var severity: Severity
    public var message: String
    public var url: URL?
    public var topic: Topic

    public init(_ severity: Severity, _ message: String, url: URL? = nil, topic: Topic = .launch) {
        self.severity = severity
        self.message = message
        self.url = url
        self.topic = topic
    }
}

public struct ResolvedContext: Sendable {
    public var agent: AgentID
    public var workingDirectory: URL
    public var projectRoot: URL?
    public var entries: [ContextEntry]
    public var diagnostics: [Diagnostic]
    public var skills: [Skill] = []

    public var launchTokens: Int {
        entries.filter { $0.timing.isLoadedAtLaunch }.reduce(0) { $0 + $1.tokens }
    }

    public init(agent: AgentID, workingDirectory: URL, projectRoot: URL?,
                entries: [ContextEntry], diagnostics: [Diagnostic]) {
        self.agent = agent
        self.workingDirectory = workingDirectory
        self.projectRoot = projectRoot
        self.entries = entries
        self.diagnostics = diagnostics
    }
}

/// Everything a resolver needs to know about the machine. Tests point
/// these at a temporary directory.
public struct ResolverEnvironment: Sendable {
    public var home: URL
    public var variables: [String: String]
    public var claudeManagedDirectory: URL

    /// The user's home folder, or `BRAINFOG_HOME` when set: a development aid
    /// that points the whole app at a throwaway folder for testing.
    public static var defaultHome: URL {
        ProcessInfo.processInfo.environment["BRAINFOG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public init(home: URL = ResolverEnvironment.defaultHome,
                variables: [String: String] = ProcessInfo.processInfo.environment,
                claudeManagedDirectory: URL = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode")) {
        self.home = home.standardizedFileURL
        self.variables = variables
        self.claudeManagedDirectory = claudeManagedDirectory
    }

    func flag(_ name: String) -> Bool {
        guard let v = variables[name]?.lowercased() else { return false }
        return v == "1" || v == "true" || v == "yes"
    }

    /// `$variable` with `~` expanded, else `default` under home.
    func directory(_ variable: String, default path: String) -> URL {
        variables[variable].map { URL(fileURLWithPath: FileSupport.expandTilde($0, home: home)) }
            ?? home.appendingPathComponent(path)
    }

    /// Claude Code's configuration folder: `CLAUDE_CONFIG_DIR` when set, else
    /// `~/.claude`. Since Claude Code 2.1.347 the user CLAUDE.md and rules
    /// load from here alone; settings, auto memory and skills live here too.
    public var claudeHome: URL {
        variables["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: FileSupport.expandTilde($0, home: home)) }
            ?? home.appendingPathComponent(".claude")
    }
    /// `.claude.json`, which moves into the configuration folder with it.
    var claudeJSON: URL {
        (variables["CLAUDE_CONFIG_DIR"] ?? "").isEmpty ? home.appendingPathComponent(".claude.json")
            : claudeHome.appendingPathComponent(".claude.json")
    }
    var codexHome: URL { directory("CODEX_HOME", default: ".codex") }
    var copilotHome: URL { directory("COPILOT_HOME", default: ".copilot") }
}

public protocol ContextResolver: Sendable {
    var agent: AgentID { get }
    func resolve(workingDirectory: URL, environment: ResolverEnvironment) -> ResolvedContext
}

public enum Resolvers {
    public static let all: [any ContextResolver] = [
        ClaudeCodeResolver(), CodexResolver(), CursorResolver(), CopilotResolver(),
        GeminiResolver(), OpenCodeResolver(), ClineResolver(), DevinResolver(),
    ]

    public static func resolveAll(workingDirectory: URL,
                                  environment: ResolverEnvironment = .init()) -> [ResolvedContext] {
        all.map { $0.resolve(workingDirectory: workingDirectory, environment: environment) }
    }
}
