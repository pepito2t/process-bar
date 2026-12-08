import ServiceManagement
import SwiftUI

@main
struct ProcessBarApp: App {
    @StateObject private var model = ProcessModel()

    var body: some Scene {
        MenuBarExtra {
            ProcessList(model: model)
        } label: {
            if model.orphans.isEmpty {
                Image(systemName: "waveform.path.ecg")
            } else {
                Label("\(model.orphans.count)", systemImage: "waveform.path.ecg.rectangle.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class ProcessModel: ObservableObject {
    @Published private(set) var sessions: [ProcessRow] = []
    @Published private(set) var commands: [ProcessRow] = []
    @Published private(set) var orphans: [ProcessRow] = []
    @Published var message: String?
    @Published private(set) var scanError: String?
    private var timer: Timer?
    private var refreshPending = false

    init() {
        launchAtLogin()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        let rows: [ProcessRow]
        let launchdJobs: Set<Int32>
        do {
            rows = try ProcessScanner.snapshot()
            launchdJobs = try ProcessScanner.launchdJobPids()
            scanError = nil
        } catch {
            scanError = "Lecture des processus impossible : \(error)"
            return
        }
        // Ports only decorate the rows: without them the list is still right.
        let listening: [Int32: Set<Int>]
        do {
            listening = try ProcessScanner.listeningPorts(user: NSUserName())
        } catch {
            listening = [:]
            scanError = "Ports illisibles : \(error)"
        }
        let byPid = Dictionary(rows.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let children = Dictionary(grouping: rows, by: \.parentPid)
        let described = { (row: ProcessRow) -> ProcessRow in
            var row = row
            row.workingDirectory = ProcessScanner.workingDirectory(of: row.pid)
            row.descendants = ProcessScanner.descendants(of: row.pid, children: children)
            row.ports = Set(([row.pid] + row.descendants).flatMap { listening[$0] ?? [] }).sorted()
            row.launchedByClaude = byPid[row.parentPid]?.isClaudeShell ?? false
            return row
        }
        let oldestFirst = { (rows: [ProcessRow]) in rows.map(described).sorted { $0.ageSeconds > $1.ageSeconds } }
        sessions = oldestFirst(rows.filter(\.isClaudeSession))
        commands = oldestFirst(rows.filter { ProcessScanner.isCommand($0, parent: byPid[$0.parentPid], user: NSUserName()) })
        orphans = oldestFirst(rows.filter { ProcessScanner.isOrphan($0, user: NSUserName(), launchdJobs: launchdJobs) })
    }

    /// Only when never registered: a person who turned it off in System Settings keeps that choice.
    private func launchAtLogin() {
        guard SMAppService.mainApp.status == .notRegistered else { return }
        do {
            try SMAppService.mainApp.register()
        } catch {
            message = "Démarrage automatique : \(error.localizedDescription)"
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
                Task { @MainActor in self?.message = "Relance de \(row.name) : \(error.localizedDescription)" }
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
        message = sent ? nil : "\(row.name) (\(row.pid)) : \(String(cString: strerror(errno)))"
        if sent { row.descendants.forEach { kill($0, signal) } }
        refreshSoon()
        return sent
    }

    /// Coalesces the refreshes asked by several signals sent at once ("Tout arrêter").
    private func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }
}

struct ProcessList: View {
    @ObservedObject var model: ProcessModel
    @State private var armedStop: Int32?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Claude")
            ForEach(model.sessions) { row in HoverRow { line(row) { confirmStop(row) } } }
            if !model.commands.isEmpty {
                header("Commandes")
                ForEach(model.commands) { row in HoverRow { line(row) { confirmStop(row) } } }
            }
            if !model.orphans.isEmpty {
                HStack {
                    header("Orphelins")
                    Spacer()
                    Button("Tout arrêter") { model.orphans.forEach { model.stop($0) } }
                        .buttonStyle(.borderless).font(.caption)
                }
                ForEach(model.orphans) { row in HoverRow { line(row) { model.stop(row) } } }
            }
            ForEach([model.scanError, model.message].compactMap { $0 }, id: \.self) { problem in
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            Divider()
            HStack {
                Spacer()
                Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }.help("Actualiser")
                Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "power") }.help("Quitter")
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 300)
        .background(RoundedWindow(radius: 14))
        .onAppear(perform: model.refresh)
    }

    /// Confirmed by a second click in place: a modal dialog closes the MenuBarExtra panel under it.
    private func confirmStop(_ row: ProcessRow) {
        guard armedStop == row.pid else {
            armedStop = row.pid
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if armedStop == row.pid { armedStop = nil } }
            return
        }
        armedStop = nil
        model.stop(row)
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func line(_ row: ProcessRow, stop: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color(row.status)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(row.title).lineLimit(1)
                    if !row.isClaudeSession {
                        ForEach(row.ports, id: \.self) { port in
                            Link(":\(port)", destination: URL(string: "http://localhost:\(port)")!)
                                .font(.caption.monospacedDigit())
                                .help("Ouvrir http://localhost:\(port)")
                        }
                    }
                }
                Text(row.summary()).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(row.ageSeconds.shortDuration).font(.caption).foregroundStyle(.secondary)
            if row.status == .stopped {
                IconButton(symbol: "play.circle.fill", help: "Reprendre", hover: .green) { model.resume(row) }
            } else if canPause(row) {
                IconButton(symbol: "pause.circle.fill", help: "Mettre en pause", hover: .orange) { model.pause(row) }
            }
            if canRestart(row) {
                IconButton(symbol: "arrow.clockwise.circle.fill", help: "Relancer", hover: .blue) { model.restart(row) }
            }
            if armedStop == row.pid {
                Button("Arrêter ?", role: .destructive, action: stop).buttonStyle(.borderless).foregroundStyle(.red).font(.caption)
            } else {
                IconButton(symbol: "stop.circle.fill", help: "Arrêter", hover: .red, action: stop)
            }
        }
        .help("\(label(row.status)) · PID \(row.pid) · \(Int(row.cpuPercent)) % CPU · \(row.memoryKB / 1024) Mo\n\(row.command)")
    }

    /// Pausing a terminal's foreground job hands the prompt back to the shell, which reads as a dead session.
    private func canPause(_ row: ProcessRow) -> Bool {
        row.isDetached && !row.isClaudeSession
    }

    /// A restarted command runs under launchd, so anything not already orphaned would turn into an orphan.
    private func canRestart(_ row: ProcessRow) -> Bool {
        row.parentPid == 1 && !row.isClaudeSession
    }

    private func color(_ status: ProcessRow.Status) -> Color {
        switch status {
        case .active: .green
        case .waiting: .orange
        case .stopped: .red
        }
    }

    private func label(_ status: ProcessRow.Status) -> String {
        switch status {
        case .active: "En ligne : travaille"
        case .waiting: "En attente"
        case .stopped: "Stoppé, mais pas éteint"
        }
    }
}

struct HoverRow<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(hovering ? 0.07 : 0)))
            .padding(.horizontal, -6)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The MenuBarExtra panel ignores SwiftUI shapes, so its corners are rounded on the AppKit side.
struct RoundedWindow: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSView { WindowHook(radius: radius) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowHook: NSView {
        let radius: CGFloat
        init(radius: CGFloat) { self.radius = radius; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            guard let window, let frame = window.contentView?.superview else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            frame.wantsLayer = true
            frame.layer?.cornerRadius = radius
            frame.layer?.cornerCurve = .continuous
            frame.layer?.masksToBounds = true
            window.invalidateShadow()
        }
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let hover: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(hovering ? hover : .secondary)
                .scaleEffect(hovering ? 1.15 : 1)
        }
        .buttonStyle(.borderless)
        .help(help)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
