import Foundation
import Testing
@testable import BrainFogCore

/// Loading rules brought in line with the agents' releases and docs between
/// 2026-11-02 and 2026-12-15, plus older gaps found in the same pass.
@Suite struct DecemberUpdateTests {
    // MARK: Claude Code

    /// 2.1.347: with CLAUDE_CONFIG_DIR set, ~/.claude instructions stop loading.
    @Test func claudeConfigDirReplacesTheHomeFolder() throws {
        let s = try Sandbox()
        try s.write(".claude/CLAUDE.md", "old user")
        try s.write(".claude/rules/old.md", "old rule")
        try s.write(".claude/skills/old/SKILL.md", "---\nname: old\n---\n")
        try s.write(".claude-work/CLAUDE.md", "work user")
        try s.write(".claude-work/rules/new.md", "new rule")
        try s.write(".claude-work/skills/new/SKILL.md", "---\nname: new\n---\n")
        try s.write(".claude-work/settings.json", #"{ "autoMemoryEnabled": false }"#)
        let env = s.env(["CLAUDE_CONFIG_DIR": "~/.claude-work"])
        let ctx = ClaudeCodeResolver().resolve(workingDirectory: s.project, environment: env)
        #expect(s.names(ctx) == ["~/.claude-work/CLAUDE.md", "~/.claude-work/rules/new.md"])
        #expect(ctx.entries.first { $0.url.path.hasSuffix(".claude/CLAUDE.md") }?.timing
            == .skipped("CLAUDE_CONFIG_DIR is set, so ~/.claude instructions are not read"))
        #expect(ctx.entries.first { $0.url.lastPathComponent == "MEMORY.md" } == nil
            || ctx.entries.first { $0.url.lastPathComponent == "MEMORY.md" }?.timing == .skipped("auto memory is off"))
        #expect(SkillResolver.resolve(agent: .claudeCode, workingDirectory: nil, environment: env).map(\.name) == ["new"])
        #expect(GlobalSyncReport.globalFile(for: .claudeCode, env: env)?.path.hasSuffix(".claude-work/CLAUDE.md") == true)
        // Unset or empty, nothing changes.
        let plain = ClaudeCodeResolver().resolve(workingDirectory: s.project, environment: s.env(["CLAUDE_CONFIG_DIR": ""]))
        #expect(s.names(plain).prefix(2) == ["~/.claude/CLAUDE.md", "~/.claude/rules/old.md"])
    }

    /// The filesystem root is skipped among the parent folders.
    @Test func claudeSkipsTheFilesystemRoot() {
        #expect(ClaudeCodeResolver.searched(above: URL(fileURLWithPath: "/a/b")).map(\.path) == ["/a", "/a/b"])
        #expect(ClaudeCodeResolver.searched(above: URL(fileURLWithPath: "/")).map(\.path) == ["/"])
    }

    /// 2.1.340: a project skill with over 64 KB of frontmatter doesn't load.
    @Test func claudeSkipsProjectSkillsWithHugeFrontmatter() throws {
        let s = try Sandbox()
        let big = "---\nname: big\ndescription: \(String(repeating: "x", count: 64 * 1024))\n---\n"
        try s.write(".claude/skills/big/SKILL.md", big, in: s.project)
        try s.write(".claude/skills/big/SKILL.md", big)
        let skills = SkillResolver.resolve(agent: .claudeCode, workingDirectory: s.project, environment: s.env())
        #expect(skills.first { $0.scope == .project }?.timing == .skipped("frontmatter over 64 KB, so Claude Code doesn’t load it"))
        #expect(skills.first { $0.scope == .user }?.timing == .launch)
    }

    /// Skills from claude.ai sit under skills/synced/<account>/ and keep
    /// loading beside a local skill of the same name.
    @Test func claudeListsSyncedSkills() throws {
        let s = try Sandbox()
        try s.write(".claude/skills/synced/acct_org/docx/SKILL.md", "---\nname: docx\n---\n")
        try s.write(".claude/skills/synced/.bucket-acct_org", "")
        try s.write(".claude/skills/docx/SKILL.md", "---\nname: docx\n---\n")
        let skills = SkillResolver.resolve(agent: .claudeCode, workingDirectory: s.project, environment: s.env())
        #expect(skills.map(\.note) == [nil, "synced from claude.ai"])
        #expect(skills.allSatisfy { $0.timing == .launch })
    }

    // MARK: Codex

    /// 0.176.0: the launch catalog leaves descriptions out unless the feature is off.
    @Test func codexSkillDescriptionsDoNotCountByDefault() throws {
        let s = try Sandbox()
        try s.write(".agents/skills/lint/SKILL.md", "---\nname: lint\ndescription: \(String(repeating: "word ", count: 50))\n---\n", in: s.project)
        let lean = try #require(SkillResolver.resolve(agent: .codex, workingDirectory: s.project, environment: s.env()).first)
        #expect(lean.tokens == TokenEstimator.estimate("lint"))
        #expect(!lean.description.isEmpty)
        try s.write(".codex/config.toml", "[features]\nomit_skill_descriptions = false\n")
        let full = try #require(SkillResolver.resolve(agent: .codex, workingDirectory: s.project, environment: s.env()).first)
        #expect(full.tokens > lean.tokens)
    }

    /// A project's .codex/skills is a skill root whatever the trust
    /// (codex-rs host_roots.rs walks disabled layers too).
    @Test func codexReadsSkillsFromProjectCodexFolders() throws {
        let s = try Sandbox()
        try s.write(".codex/skills/deploy/SKILL.md", "---\nname: deploy\n---\n", in: s.project)
        #expect(SkillResolver.resolve(agent: .codex, workingDirectory: s.project, environment: s.env()).map(\.name) == ["deploy"])
        try s.write(".codex/config.toml", "[projects.\"\(s.project.path)\"]\ntrust_level = \"untrusted\"\n")
        #expect(SkillResolver.resolve(agent: .codex, workingDirectory: s.project, environment: s.env()).map(\.name) == ["deploy"])
    }

    /// A home with memories on and no v1 folder starts on memories_v2.
    @Test func codexPicksTheMemoryStore() throws {
        let s = try Sandbox()
        let codex = s.home.appendingPathComponent(".codex")
        try s.write(".codex/config.toml", "[features]\nmemories = true\n")
        try s.write(".codex/memories_v2/a.md", "new")
        var config = CodexConfig(codexHome: codex, cwd: s.project)
        #expect(config.usesMemoriesV2(codexHome: codex))
        let ctx = CodexResolver().resolve(workingDirectory: s.project, environment: s.env())
        #expect(ctx.entries.contains { $0.url.path.hasSuffix("memories_v2/a.md") })

        // An existing v1 folder keeps v1, unless the version is set.
        try s.write(".codex/memories/b.md", "old")
        config = CodexConfig(codexHome: codex, cwd: s.project)
        #expect(!config.usesMemoriesV2(codexHome: codex))
        let v1 = CodexResolver().resolve(workingDirectory: s.project, environment: s.env())
        #expect(v1.entries.contains { $0.url.path.hasSuffix("memories/b.md") })
        #expect(!v1.entries.contains { $0.url.path.hasSuffix("memories_v2/a.md") })
        try s.write(".codex/config.toml", "[features]\nmemories = true\n[memories]\nversion = \"v2\"\n")
        #expect(CodexConfig(codexHome: codex, cwd: s.project).usesMemoriesV2(codexHome: codex))
        // The v2 database is never mistaken for a v1 one.
        try s.write(".codex/memories_v2_1.sqlite", "")
        #expect(CodexMemoryStore(codexHome: codex) == nil)
        #expect(CodexMemoryStore(codexHome: codex, v2: true) != nil)
    }

    // MARK: Copilot

    /// CLI 1.0.108: .github/mcp.json is ignored beside a .mcp.json.
    @Test func copilotIgnoresGithubMcpBesideMcpJson() throws {
        let s = try Sandbox()
        try s.write(".github/mcp.json", #"{ "mcpServers": { "only": { "command": "gh" }, "db": { "command": "gh" } } }"#, in: s.project)
        var files = MCPResolver.editableFiles(for: .copilot, project: s.project, environment: s.env())
        #expect(files.first?.file.path.hasSuffix(".github/mcp.json") == true)

        try s.write(".mcp.json", #"{ "mcpServers": { "db": { "command": "root" } } }"#, in: s.project)
        let servers = MCPResolver.resolve(agent: .copilot, project: s.project, environment: s.env())
        #expect(servers.first { $0.command == "root" }?.note == "Copilot CLI; shared with Claude Code")
        #expect(servers.filter { $0.command == "gh" }.allSatisfy { $0.note == MCPResolver.copilotShadowedNote && !$0.editable })
        files = MCPResolver.editableFiles(for: .copilot, project: s.project, environment: s.env())
        #expect(files.first?.file.lastPathComponent == ".mcp.json")

        // A file without the mcpServers wrapper is ignored just the same.
        try s.write(".github/mcp.json", #"{ "only": { "command": "bare" } }"#, in: s.project)
        let bare = MCPResolver.resolve(agent: .copilot, project: s.project, environment: s.env())
        #expect(bare.first { $0.command == "bare" }?.note == MCPResolver.copilotShadowedNote)
    }

    /// Approvals for .mcp.json servers also come from user and managed settings.
    @Test func claudeMcpApprovalsFromUserSettings() throws {
        let s = try Sandbox()
        try s.write(".mcp.json", #"{ "mcpServers": { "a": { "command": "a" }, "b": { "command": "b" }, "c": { "command": "c" } } }"#, in: s.project)
        try s.write(".claude/settings.json", #"{ "enabledMcpjsonServers": ["a"] }"#)
        try s.write("managed/managed-settings.json", #"{ "disabledMcpjsonServers": ["b"] }"#, in: s.root)
        // Enabling it elsewhere doesn't undo a rejection.
        try s.write(".claude/settings.local.json", #"{ "enabledMcpjsonServers": ["b"] }"#, in: s.project)
        let servers = MCPResolver.resolve(agent: .claudeCode, project: s.project, environment: s.env())
        #expect(servers.first { $0.name == "a" }?.needsApproval == false)
        #expect(servers.first { $0.name == "b" }?.enabled == false)
        #expect(servers.first { $0.name == "c" }?.needsApproval == true)
    }

    @Test func copilotInstructionScopes() throws {
        let s = try Sandbox()
        let mid = s.project.appendingPathComponent("a"), cwd = mid.appendingPathComponent("b")
        for dir in [s.project, mid, cwd] { try s.write(".claude/CLAUDE.md", "x", in: dir) }
        try s.write(".github/instructions/cloud.instructions.md", "---\napplyTo: \"**\"\nexcludeAgent: \"cloud-agent\"\n---\nx", in: s.project)
        try s.write(".github/instructions/review.instructions.md", "---\napplyTo: \"**\"\nexcludeAgent: \"code-review\"\n---\nx", in: s.project)
        let ctx = CopilotResolver().resolve(workingDirectory: cwd, environment: s.env())
        #expect(s.names(ctx) == ["~/code/app/.claude/CLAUDE.md", "~/code/app/a/.claude/CLAUDE.md", "~/code/app/a/b/.claude/CLAUDE.md",
                                 "~/code/app/.github/instructions/review.instructions.md"])
        #expect(ctx.entries.first { $0.url.lastPathComponent == "cloud.instructions.md" }?.timing
            == .skipped("excludeAgent names cloud-agent, which Copilot CLI honours too"))
    }

    // MARK: Devin

    @Test func devinRulesAreFoundRecursively() throws {
        let s = try Sandbox()
        try s.write(".devin/rules/team/style.md", "---\ntrigger: always_on\n---\nx", in: s.project)
        try s.write(".windsurf/rules/a/b/deep.md", "---\ntrigger: always_on\n---\nx", in: s.project)
        try s.write(".devin/rules/mine/own.md", "---\ntrigger: always_on\n---\nx")
        let ctx = DevinResolver().resolve(workingDirectory: s.project, environment: s.env())
        let names = ctx.entries.filter(\.timing.isLoadedAtLaunch).map(\.url.lastPathComponent)
        #expect(names == ["own.md", "style.md", "deep.md"])
    }

    @Test func devinImportsSkillsBehindTheirSwitches() throws {
        let s = try Sandbox()
        try s.write(".kiro/skills/k/SKILL.md", "---\nname: k\n---\n", in: s.project)
        try s.write(".codex/skills/group/c/SKILL.md", "---\nname: c\n---\n", in: s.project)
        try s.write(".github/skills/g/SKILL.md", "---\nname: g\n---\n", in: s.project)
        try s.write(".kiro/skills/hk/SKILL.md", "---\nname: hk\n---\n")
        try s.write(".codex/skills/hc/SKILL.md", "---\nname: hc\n---\n")
        // CODEX_HOME is not followed for the import.
        let env = s.env(["CODEX_HOME": s.root.appendingPathComponent("elsewhere").path])
        let all = SkillResolver.resolve(agent: .devin, workingDirectory: s.project, environment: env)
        #expect(Set(all.map(\.name)) == ["k", "c", "g", "hk", "hc"])
        #expect(all.first { $0.name == "k" }?.note == "imported from Kiro")

        try s.write(".config/devin/config.json", #"{ "read_config_from": { "kiro": false, "codex": false, "copilot": false } }"#)
        #expect(SkillResolver.resolve(agent: .devin, workingDirectory: s.project, environment: env).isEmpty)
    }

    // MARK: Antigravity

    /// CLI v1.5.30: a Jujutsu repository's .jj marks the root.
    @Test func antigravityTreatsJjAsARepositoryRoot() throws {
        let s = try Sandbox()
        let repo = s.home.appendingPathComponent("jj"), cwd = repo.appendingPathComponent("svc")
        try s.write(".jj/repo", "", in: repo)
        try s.write("AGENTS.md", "root", in: repo)
        try s.write(".agents/skills/up/SKILL.md", "---\nname: up\n---\n", in: repo)
        try s.write("AGENTS.md", "svc", in: cwd)
        #expect(GeminiResolver.antigravityRoot(of: cwd)?.path == repo.path)
        let ctx = GeminiResolver().resolve(workingDirectory: cwd, environment: s.env())
        #expect(ctx.entries.contains { $0.url.path == repo.appendingPathComponent("AGENTS.md").path })
        #expect(SkillResolver.resolve(agent: .geminiCLI, workingDirectory: cwd, environment: s.env()).map(\.name) == ["up"])
    }

    // MARK: Grok Build

    @Test func cursorIsNowCalledGrokBuild() throws {
        #expect(AgentID.cursor.displayName == "Grok Build")
        #expect(AgentID.cursor.rawValue == "cursor")
        let s = try Sandbox()
        let ctx = CursorResolver().resolve(workingDirectory: s.project, environment: s.env())
        #expect(ctx.diagnostics.contains { $0.message.contains("grok CLI") })
    }
}
