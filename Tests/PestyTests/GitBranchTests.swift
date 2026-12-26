import XCTest
@testable import Pesty

final class GitBranchTests: XCTestCase {
    func testBareBranchNames() {
        for (text, name) in [
            "main": "main", " personal/paste-features\n": "personal/paste-features", "`feature/login`": "feature/login",
            "origin/some-thing": "some-thing", "refs/heads/fix/a": "fix/a", "remotes/origin/main": "main",
            "rahait-engineer:personal/paste-features": "personal/paste-features", "release/1.4.0": "release/1.4.0",
            "dependabot/npm_and_yarn/lodash-4.17.21": "dependabot/npm_and_yarn/lodash-4.17.21",
            "ABC-123-fix-login": "ABC-123-fix-login", "135-fix-dark-mode": "135-fix-dark-mode", "fix/größe": "fix/größe"
        ] { XCTAssertEqual(GitBranch.name(in: text), name, text) }
    }

    func testOtherWordsAreNotBranches() {
        for text in ["", "hello", "momenbasel/pesty", "and/or", "text/plain", "12/24/2026", "/usr/local/bin", "docs/setup.md",
                     "test/FooTests.swift", "~/fix/a", "fix/", "fix/a..b", "UTF-8", "ISO-8859-1", "2026-12-26", "v1.5.0",
                     "72b7cce2cf8f30a9eec69f0206e121dee51f8dc3", "name@example.com", "#5B8DEF", "HEAD",
                     "https://github.com/momenbasel/pesty", "Bitte main nehmen", "well-known", "+49-170-1234567"] {
            XCTAssertNil(GitBranch.name(in: text), text)
        }
    }

    func testCommandsNameTheirBranch() {
        for (text, name) in [
            "git switch login": "login", "git switch -c new-ui origin/main": "new-ui", "$ git checkout -b feature/x": "feature/x",
            "git checkout paste-features": "paste-features", "git push -u origin feature/x": "feature/x",
            "git push origin HEAD:refs/heads/topic-a": "topic-a", "git push origin +local:remote-name": "remote-name",
            "cd app && git fetch origin && git merge origin/dev-2": "dev-2", "git -C /tmp/app rebase main": "main",
            "git branch -m old new-name": "new-name", "git branch new-name main": "new-name",
            "git worktree add ../app-b -b side": "side", "git stash; git switch 'login'; make": "login",
            "On branch personal/paste\nnothing to commit": "personal/paste", "Auf Branch main\nnichts zu committen": "main",
            "Switched to a new branch 'login'": "login", "Zu Branch 'login' gewechselt": "login"
        ] { XCTAssertEqual(GitBranch.name(in: text), name, text) }
    }

    func testCommandsWithoutABranch() {
        for text in ["git status --short", "git checkout -- README", "git checkout README.md", "git rebase -i HEAD~3",
                     "git checkout 72b7cce", "git push origin v1.5.0", "git push --force", "git commit -m main",
                     "I use git switch often", "git push is really broken", "On branch management in small teams?".lowercased()] {
            XCTAssertNil(GitBranch.name(in: text), text)
        }
    }

    func testLinksToABranch() {
        for (text, name) in [
            "https://github.com/a/b/tree/personal/paste-features": "personal/paste-features",
            "https://github.com/a/b/tree/main/Sources/Pesty": "main",
            "https://gitlab.com/group/sub/b/-/tree/login?ref_type=heads": "login",
            "https://bitbucket.org/a/b/branch/feature/x": "feature/x"
        ] { XCTAssertEqual(GitBranch.name(in: text), name, text) }
        for text in ["https://example.com/tree/oak", "https://github.com/a/b/tree/72b7cce", "https://github.com/a/tree"] {
            XCTAssertNil(GitBranch.name(in: text), text)
        }
    }

    func testTheFilterFindsBranchesAcrossTypesAndCountsThemTwice() {
        let items = [
            ClipItem(type: .text, text: "feature/x"), ClipItem(type: .text, text: "note"),
            ClipItem(type: .link, text: "https://github.com/a/b/tree/main"),
            ClipItem(type: .file, text: "main", fileURLs: ["file:///tmp/main"])
        ]
        XCTAssertEqual(ClipFilter.applying(type: .branch, searchText: "", to: items).map(\.id), [items[0].id, items[2].id])
        XCTAssertEqual(ClipFilter.applying(type: .branch, searchText: "feat", to: items).map(\.id), [items[0].id])
        let counts = ClipFilter.typeCounts(in: items)
        XCTAssertEqual(counts[.branch], 2)
        XCTAssertEqual(counts[.text], 2)
        XCTAssertEqual(ClipFilter.availableTypes(in: items), [.text, .link, .file, .branch])
    }

    /// The bar counts its clips whenever it redraws.
    func testAFullHistoryIsCountedQuickly() {
        let samples = ["feature/login-page", "git push origin main && echo done",
                       String(repeating: "Ein längerer Absatz über git und Branches. ", count: 80),
                       String(repeating: "let value = compute(index)\n", count: 120), "https://github.com/a/b/tree/main"]
        let items = (0..<5000).map { ClipItem(type: .text, text: samples[$0 % samples.count] + "\n\($0)") }
        let expected = ClipFilter.typeCounts(in: items)
        let start = ContinuousClock.now
        for _ in 0..<5 { XCTAssertEqual(ClipFilter.typeCounts(in: items), expected) }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }
}
