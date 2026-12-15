import Foundation

/// Models the project rules and AGENTS.md of the Grok Build desktop app
/// (Cursor until 2026-11-30) and its legacy `cursor-agent` CLI. Closed
/// source; this follows docs.grok.com/build/agents-window. User and team
/// rules live in its settings and dashboard, not in files, so they cannot
/// be listed. The unified `grok` CLI reads a different set and is not modelled.
/// See docs/DESIGN.md §3.
public struct CursorResolver: ContextResolver {
    public let agent = AgentID.cursor

    public init() {}

    public func resolve(workingDirectory: URL, environment env: ResolverEnvironment) -> ResolvedContext {
        // Cursor works from the folder it opened, so that is the workspace root.
        let cwd = workingDirectory.standardizedFileURL
        let projectRoot = FileSupport.gitRoot(of: cwd)
        var list = EntryList(agent: agent)

        list.diagnostics.append(.init(.info,
            "User Rules (Customize → Rules) and Team Rules are stored by Grok Build, not in files, so they are not shown here."))
        // https://docs.grok.com/build/features/project-rules
        list.diagnostics.append(.init(.info,
            "This shows the Grok Build desktop app (formerly Cursor) and the legacy cursor-agent CLI. The unified grok CLI reads other files: ~/.grok, .grok/rules/*.md, and AGENTS.md and CLAUDE.md in every folder from the repository root to the working folder; it ignores .mdc rules.",
            topic: .onDemand))

        // 1. Project rules at the workspace root.
        addRules(in: cwd.appendingPathComponent(".cursor/rules"), nested: nil, into: &list)

        // 2. AGENTS.md at the root; CLAUDE.md only through the CLI.
        list.add(cwd.appendingPathComponent("AGENTS.md"), scope: .project)
        list.add(cwd.appendingPathComponent("CLAUDE.md"), scope: .project,
                 note: "read by the legacy CLI (cursor-agent); the desktop app does not document it")

        // 3. Legacy single-file rules.
        let legacy = cwd.appendingPathComponent(".cursorrules")
        if list.add(legacy, scope: .project, note: "legacy format, still read") != nil {
            list.diagnostics.append(.init(.info,
                ".cursorrules is deprecated; move it to .cursor/rules.", url: legacy))
        }

        return list.finish(workingDirectory: cwd, projectRoot: projectRoot)
    }

    private func addRules(in dir: URL, nested: String?, into list: inout EntryList) {
        guard FileSupport.isDirectory(dir) else { return }
        for url in FileSupport.walk(dir, skipHidden: false) { addRule(url, nested: nested, into: &list) }
    }

    /// One rule file. `nested` is the folder (relative to the workspace)
    /// whose `.cursor/rules` holds it, or nil for the root.
    private func addRule(_ url: URL, nested: String?, into list: inout EntryList) {
        switch url.pathExtension {
        case "mdc": break
        case "md":
            list.add(url, scope: .rule, timing: .skipped("Grok Build only reads .mdc rule files"))
            return
        default: return
        }
        let yaml = Frontmatter.split(FileSupport.read(url) ?? "").yaml ?? ""
        let always = Frontmatter.scalar("alwaysApply", in: yaml)?.lowercased() == "true"
        let globs = Frontmatter.list("globs", in: yaml).flatMap(Frontmatter.commaList)
        let description = Frontmatter.scalar("description", in: yaml)

        var timing: LoadTiming
        if always {
            timing = .launch
        } else if !globs.isEmpty {
            timing = .onDemand("when files matching \(globs.joined(separator: ", ")) are in context")
        } else if let description {
            timing = .onDemand("when the agent judges it relevant: \(description)")
        } else {
            timing = .onDemand("only when @-mentioned in chat")
        }
        if let nested, case .launch = timing {
            timing = .onDemand("when working in \(nested)/")
        }
        list.add(url, scope: .rule, timing: timing)
    }
}
