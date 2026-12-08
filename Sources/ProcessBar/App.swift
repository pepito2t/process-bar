import ServiceManagement
import SwiftUI

@main
struct ProcessBarApp: App {
    @StateObject private var model = ProcessModel()

    var body: some Scene {
        MenuBarExtra {
            ProcessList(model: model)
        } label: {
            Image(nsImage: MenuBarIcon.image(orphans: model.orphans.count))
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class ProcessModel: ObservableObject {
    @Published private(set) var agents: [ProcessRow] = []
    @Published private(set) var commands: [ProcessRow] = []
    @Published private(set) var orphans: [ProcessRow] = []
    /// An action's error, shown until it is stale: otherwise one failed click would stay red forever.
    @Published var message: String? {
        didSet { clearLater(message) }
    }
    @Published private(set) var scanError: String?
    @Published private(set) var containers: [Container] = []
    @Published private(set) var engine: Engine = Docker.docker == nil ? .missing : .stopped
    /// Docker is only asked while someone looks: a `docker ps` costs ~250 ms.
    var panelOpen = false
    private var timer: Timer?
    private var refreshPending = false
    private var scanning = false
    private var dockerScanning = false
    /// A built update, installed once the panel is closed so it does not vanish under the pointer.
    private var builtUpdate: String?
    private var updating = false

    enum Engine { case running, stopped, switching, missing }

    init() {
        launchAtLoginOnFirstRun()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
                if self?.panelOpen == true { self?.refreshDocker() }
                self?.reinstallIfClosed()
            }
        }
        checkForUpdate()
        Timer.scheduledTimer(withTimeInterval: Updater.checkEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdate() }
        }
    }

    func checkForUpdate() {
        guard let installed = Updater.installed, !updating, builtUpdate == nil else { return }
        updating = true
        Task { [weak self] in
            let result = await Task.detached(priority: .background) {
                Result { () -> Bool in
                    guard try Updater.newerCommit(in: installed.source, than: installed.commit) != nil else { return false }
                    try Updater.build(installed.source)
                    return true
                }
            }.value
            self?.updating = false
            switch result {
            case .success(let built): if built { self?.builtUpdate = installed.source }
            case .failure(let error): self?.message = "Update failed: \(error)"
            }
        }
    }

    private func reinstallIfClosed() {
        guard let source = builtUpdate, !panelOpen else { return }
        builtUpdate = nil
        do {
            try Updater.reinstall(from: source)
        } catch {
            message = "Update failed: \(error)"
        }
    }

    private func clearLater(_ shown: String?) {
        guard let shown else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8)) // only fails when cancelled, and nothing cancels it
            if self?.message == shown { self?.message = nil }
        }
    }

    func refreshDocker() {
        guard !dockerScanning, engine != .switching, engine != .missing else { return }
        dockerScanning = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Result { try Docker.containers() } }.value
            self?.showDocker(result)
        }
    }

    private func showDocker(_ result: Result<[Container], any Error>) {
        dockerScanning = false
        guard engine != .switching else { return }
        switch result {
        case .success(let found):
            containers = found.filter(\.isRunning) + found.filter { !$0.isRunning }
            engine = .running
        case .failure(let error) where error is ProcessScanner.ScanError:
            // `docker ps` fails when the engine is down; that is how a stopped colima shows.
            containers = []
            engine = .stopped
        case .failure(let error):
            message = "Docker: \(error)"
        }
    }

    func setColima(running: Bool) {
        engine = .switching
        Task { [weak self] in
            let result = await Task.detached { Result { try Docker.setColima(running: running) } }.value
            if case .failure(let error) = result { self?.message = "Colima: \(error)" }
            self?.engine = .stopped
            self?.refreshDocker()
        }
    }

    /// `start`, `stop` or `restart`; `docker stop` waits up to 10 s for the container.
    func perform(_ command: String, on container: Container) {
        Task { [weak self] in
            let result = await Task.detached { Result { try Docker.perform(command, on: container) } }.value
            if case .failure(let error) = result { self?.message = "\(container.name): \(error)" }
            self?.refreshDocker()
        }
    }

    /// Logs or a shell of a container, in a new terminal.
    func openInTerminal(_ arguments: [String], of container: Container, title: String, keepOpen: Bool = false) {
        guard let docker = Docker.docker else { return }
        Task { [weak self] in
            let result = await Task.detached { Result { try TerminalWindow.open([docker] + arguments, title: title, keepOpen: keepOpen) } }.value
            switch result {
            case .success(let app): TerminalWindow.activate(app)
            case .failure(let error): self?.message = "\(container.name): \(error)"
            }
        }
    }

    func reveal(_ row: ProcessRow) {
        Task { [weak self] in
            let result = await Task.detached { Result { try TerminalWindow.focus(pid: row.pid, folder: (row.workingDirectory as NSString).lastPathComponent) } }.value
            switch result {
            case .success(let app): TerminalWindow.activate(app)
            case .failure: self?.message = "No terminal window for \(row.title)"
            }
        }
    }

    /// The scan takes ~150 ms of `ps` and `lsof`, so it runs off the main thread to keep the panel smooth.
    func refresh() {
        guard !scanning else { return }
        scanning = true
        let user = NSUserName()
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { ProcessScanner.scan(user: user) }.value
            self?.show(result)
        }
    }

    private func show(_ result: Result<Scan, any Error>) {
        scanning = false
        switch result {
        case .success(let scan):
            agents = scan.agents
            commands = scan.commands
            orphans = scan.orphans
            scanError = scan.problem
        case .failure(let error):
            scanError = "Can't read processes: \(error)"
        }
    }

    /// On by default, once: unchecking the box afterwards must stick.
    private func launchAtLoginOnFirstRun() {
        let key = "launchAtLoginSetUp"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard SMAppService.mainApp.status != .enabled else { return }
        do {
            try SMAppService.mainApp.register()
        } catch {
            message = "Launch at login: \(error.localizedDescription)"
        }
    }

    func stop(_ row: ProcessRow) {
        guard send(SIGTERM, to: row) else { return }
        DispatchQueue.global().async { [weak self] in
            Self.killIfStillRunning(row.tree)
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    func pause(_ row: ProcessRow) { send(SIGSTOP, to: row) }
    func resume(_ row: ProcessRow) { send(SIGCONT, to: row) }

    /// Stops the process, then starts the same command again in the same folder, detached like the original.
    func restart(_ row: ProcessRow) {
        let folder = row.workingDirectory.isEmpty ? NSHomeDirectory() : row.workingDirectory
        guard send(SIGTERM, to: row) else { return }
        DispatchQueue.global().async { [weak self] in
            Self.killIfStillRunning(row.tree)
            do {
                try Self.relaunch(row.command, in: folder, name: row.name)
            } catch {
                Task { @MainActor in self?.message = "Restarting \(row.name): \(error.localizedDescription)" }
            }
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    // shortcut: the command comes from `ps`, so arguments lose their quoting and the original environment (PORT=…, NODE_ENV)
    // is replaced by the login shell's; fine for dev servers, read KERN_PROCARGS2 if a restart must keep them.
    nonisolated static func relaunch(_ command: String, in folder: String, name: String) throws {
        // A `/` in the name (`pnpm @scope/api`) would point the log into a missing folder and zsh would skip the command.
        let log = NSHomeDirectory() + "/Library/Logs/ProcessBar-\(name.replacingOccurrences(of: "/", with: "-")).log"
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "cd \(quoted(folder)) && nohup \(command) > \(quoted(log)) 2>&1 &"]
        try shell.run()
        shell.waitUntilExit()
        guard shell.terminationStatus == 0 else { throw RelaunchError.shellFailed(shell.terminationStatus) }
    }

    enum RelaunchError: Error { case shellFailed(Int32) }

    /// Some processes catch SIGTERM and keep running, so after 5 s the survivors get SIGKILL.
    /// The whole tree: a killed parent never passes SIGKILL on, so `vite` would outlive its `pnpm`.
    nonisolated static func killIfStillRunning(_ pids: [Int32]) {
        let alive = { pids.filter { kill($0, 0) == 0 } }
        for _ in 0..<50 where !alive().isEmpty { usleep(100_000) }
        alive().forEach { kill($0, SIGKILL) }
    }

    /// A process that already exited (ESRCH) counts as sent: the row was only stale.
    /// Children get the signal too, so pausing or stopping `pnpm dev` also reaches the server it started.
    @discardableResult
    private func send(_ signal: Int32, to row: ProcessRow) -> Bool {
        let sent = kill(row.pid, signal) == 0 || errno == ESRCH
        message = sent ? nil : "\(row.name) (\(row.pid)): \(String(cString: strerror(errno)))"
        if sent { row.descendants.forEach { kill($0, signal) } }
        refreshSoon()
        return sent
    }

    /// Coalesces the refreshes asked by several signals sent at once ("Stop all").
    private func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }
}

func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
