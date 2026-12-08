import Foundation

/// Each install is a build of the person's own clone, so updating is: pull `main`, build, reinstall.
enum Updater {
    static let checkEvery: TimeInterval = 6 * 3_600
    private static let git = "/usr/bin/git"

    /// Written by `install.sh`; a build that did not come from it never updates itself.
    static var installed: (source: String, commit: String)? {
        guard let info = Bundle.main.infoDictionary, let source = info["ProcessBarSource"] as? String,
              let commit = info["ProcessBarCommit"] as? String, !commit.isEmpty else { return nil }
        return (source, commit)
    }

    /// The `main` commit to install, or nil. A clone on another branch, with local changes or commits,
    /// is someone working on it and is left alone.
    static func newerCommit(in source: String, than built: String) throws -> String? {
        func git(_ arguments: String...) throws -> String {
            try ProcessScanner.run(Self.git, ["-C", source] + arguments).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard try git("rev-parse", "--abbrev-ref", "HEAD") == "main",
              try git("status", "--porcelain", "--untracked-files=no").isEmpty else { return nil }
        _ = try git("fetch", "--quiet", "origin", "main")
        guard try git("rev-list", "--count", "origin/main..HEAD") == "0" else { return nil }
        let latest = try git("rev-parse", "origin/main")
        return latest == built ? nil : latest
    }

    /// The slow part that can fail, done while the running app stays as it is.
    static func build(_ source: String) throws {
        _ = try ProcessScanner.run(git, ["-C", source, "merge", "--ff-only", "--quiet", "origin/main"])
        _ = try ProcessScanner.run("/usr/bin/swift", ["build", "-c", "release", "--package-path", source])
    }

    /// `install.sh` quits this app and opens the new build, so it runs detached to outlive it.
    static func reinstall(from source: String) throws {
        let log = NSHomeDirectory() + "/Library/Logs/ProcessBar-update.log"
        _ = try ProcessScanner.run("/bin/zsh", ["-c", "cd \(quoted(source)) && nohup ./install.sh > \(quoted(log)) 2>&1 &"],
                                   readsOutput: false)
    }
}
