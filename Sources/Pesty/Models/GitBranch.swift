import Foundation
import os
import UniformTypeIdentifiers

/// Finds the Git branch a copied text is about: a bare branch name, a Git
/// command, what Git prints after switching, or a link to a branch.
///
/// A branch can have almost any name, so a bare word counts only when it is
/// one of the usual main branches, starts with a usual prefix (`feature/…`) or
/// looks like a ticket (`ABC-123-title`). Where Git itself says that a branch
/// follows, any valid name does.
enum GitBranch {
    /// Longer texts are documents and logs, not something to paste a branch from.
    private static let maximumLength = 4000

    private static let mainNames: Set<String> = ["main", "master", "develop", "trunk"]
    private static let prefixes: Set<String> = [
        "feature", "feat", "fix", "bugfix", "bug", "hotfix", "release", "chore", "docs", "refactor", "test",
        "ci", "build", "perf", "style", "revert", "dependabot", "renovate", "personal", "user", "wip",
        "experiment", "spike", "dev", "integration", "maintainer", "task", "issue", "story", "epic", "topic",
        "claude", "codex", "copilot", "cursor", "agent", "t3"
    ]
    private static let remotes: Set<String> = ["origin", "upstream", "fork"]
    private static let announcements = [
        "On branch ", "Auf Branch ", "Switched to branch ", "Switched to a new branch ",
        "Zu Branch ", "Zu neuem Branch "
    ]

    /// The bar asks about every clip whenever it redraws. Keyed by hash, so the
    /// text of a deleted clip is not kept in memory.
    private static let known = OSAllocatedUnfairLock(initialState: [Int: String?]())
    private static let maximumKnown = 20_000

    static func name(in item: ClipItem) -> String? {
        switch item.type {
        case .text, .richText, .link: break
        case .image, .file, .color: return nil
        }
        guard let text = item.text, mayMention(text) else { return nil }
        let key = text.hashValue
        if let found = known.withLock({ $0[key] }) { return found }
        let name = name(in: text)
        known.withLock {
            if $0.count >= maximumKnown { $0.removeAll() }
            $0[key] = .some(name)
        }
        return name
    }

    static func name(in text: String) -> String? {
        guard mayMention(text) else { return nil }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.utf8.contains(where: { $0 == 0x20 || $0 == 0x0A || $0 == 0x09 }) {
            return text.hasPrefix("http") ? linked(text) : bareName(text)
        }
        for line in text.split(whereSeparator: \.isNewline) {
            if let name = announced(line) ?? commanded(line) { return name }
        }
        return nil
    }

    /// Rules out most long texts without looking at their characters: they have
    /// to contain a command or a message of Git. Names and links are short.
    private static func mayMention(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            if bytes.count <= 300 { return true }
            guard bytes.count <= maximumLength else { return false }
            return memmem(bytes.baseAddress, bytes.count, "git ", 4) != nil
                || memmem(bytes.baseAddress, bytes.count, "ranch ", 6) != nil
        }
    }

    // MARK: Bare names

    private static func bareName(_ word: String) -> String? {
        var name = word.trimmingCharacters(in: CharacterSet(charactersIn: "`'\""))
        // GitHub copies the head of a pull request as "owner:branch".
        if let colon = name.firstIndex(of: ":"), name[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
            name = String(name[name.index(after: colon)...])
        }
        let local = withoutRemote(name)
        guard isPlausible(local) else { return nil }
        // "origin/anything" can only be a branch.
        if local != name || mainNames.contains(local) { return local }
        if let slash = local.firstIndex(of: "/") {
            return prefixes.contains(local[..<slash].lowercased()) ? local : nil
        }
        // ABC-123-title, as issue trackers suggest it, or 123-some-title, as
        // GitHub does.
        let ticket = #"^([A-Z][A-Z0-9]{1,9}-\d+(-[a-z][a-zA-Z0-9]*)(-[a-zA-Z0-9]+)*|\d+(-[a-z][a-z0-9]*){2,}(-[a-z0-9]+)*)$"#
        guard local.contains("-"), local.range(of: ticket, options: .regularExpression) != nil else { return nil }
        return local
    }

    private static func withoutRemote(_ name: String) -> String {
        var name = Substring(name)
        for prefix in ["refs/heads/", "refs/remotes/", "remotes/"] where name.hasPrefix(prefix) {
            name = name.dropFirst(prefix.count)
        }
        if let slash = name.firstIndex(of: "/"), remotes.contains(String(name[..<slash])) {
            name = name[name.index(after: slash)...]
        }
        return String(name)
    }

    /// Git's own rules for a name, less what would rather be a file, a commit,
    /// a version tag or a revision.
    private static func isPlausible(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 200,
              name.allSatisfy({ $0.isLetter || $0.isNumber || "-_./#+@".contains($0) }),
              name.contains(where: \.isLetter),
              let first = name.first, let last = name.last, !"-/.@".contains(first), !"/.".contains(last),
              !name.contains(".."), !name.contains("//"), !name.contains("/."),
              !name.hasPrefix("HEAD"), !name.hasPrefix("refs/") else { return false }
        if name.range(of: #"^([0-9a-f]{7,40}|v?\d+(\.\d+)+.*)$"#, options: .regularExpression) != nil { return false }
        let fileExtension = (name as NSString).pathExtension
        guard fileExtension.contains(where: \.isLetter), let type = UTType(filenameExtension: fileExtension) else { return true }
        return type.isDynamic
    }

    // MARK: Git's output and commands

    private static func announced(_ line: Substring) -> String? {
        guard let start = announcements.first(where: line.hasPrefix),
              let word = line.dropFirst(start.count).split(separator: " ").first else { return nil }
        let name = word.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return isPlausible(name) ? name : nil
    }

    private static func commanded(_ line: Substring) -> String? {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        for (index, word) in words.enumerated() where word == "git" {
            // At the start, after a prompt or after another command; not in the
            // middle of a sentence.
            guard index == 0 || ["$", "%", ">", "❯", "➜", "&&", "||", ";", "sudo"].contains(words[index - 1])
                    || words[index - 1].hasSuffix(";") else { continue }
            var arguments: [String] = []
            for argument in words[(index + 1)...] {
                if ["&&", "||", "|", ";"].contains(argument) || argument.hasPrefix("#") { break }
                arguments.append(argument.trimmingCharacters(in: CharacterSet(charactersIn: "'\";`")))
                if argument.hasSuffix(";") { break }
            }
            while let option = arguments.first, ["-C", "-c"].contains(option) { arguments.removeFirst(min(2, arguments.count)) }
            guard let command = arguments.first else { continue }
            if let name = branch(of: command, arguments: Array(arguments.dropFirst())) { return name }
        }
        return nil
    }

    private static func branch(of command: String, arguments: [String]) -> String? {
        let words = arguments.filter { !$0.hasPrefix("-") }
        func follows(_ options: String...) -> String? {
            arguments.firstIndex(where: options.contains).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        let candidate: String?
        switch command {
        case "switch":
            candidate = follows("-c", "-C", "--create", "--force-create", "--orphan") ?? (words.count == 1 ? words[0] : nil)
        case "checkout":
            guard !arguments.contains("--") else { return nil }
            candidate = follows("-b", "-B", "--orphan") ?? (words.count == 1 ? words[0] : nil)
        case "merge", "rebase":
            candidate = words.count == 1 ? words[0] : nil
        case "branch":
            // "branch new [start]", but "branch -m [old] new".
            candidate = words.count > 2 ? nil : arguments.contains { ["-m", "-M", "--move"].contains($0) } ? words.last : words.first
        case "push", "pull", "fetch":
            guard words.count == 2, remotes.contains(words[0]) else { return nil }
            // "local:remote", and "+" to force it.
            candidate = words[1].split(separator: ":").last.map { $0.hasPrefix("+") ? String($0.dropFirst()) : String($0) }
        case "worktree":
            guard words.first == "add" else { return nil }
            candidate = follows("-b", "-B") ?? (words.count == 3 ? words[2] : nil)
        default:
            candidate = nil
        }
        return candidate.map(withoutRemote).flatMap { isPlausible($0) ? $0 : nil }
    }

    // MARK: Links

    /// …/owner/repo/tree/<branch> on GitHub and GitLab, …/branch/<branch> on
    /// Bitbucket. A folder may follow the branch, and only the server knows
    /// where it begins.
    private static func linked(_ text: String) -> String? {
        guard let path = URLComponents(string: text)?.path else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard let marker = parts.dropFirst(2).firstIndex(where: { $0 == "tree" || $0 == "branch" }),
              marker + 1 < parts.count else { return nil }
        let rest = parts[(marker + 1)...]
        let name = prefixes.contains(rest.first!.lowercased()) ? rest.joined(separator: "/") : rest.first!
        return isPlausible(name) ? name : nil
    }
}
