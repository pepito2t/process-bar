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
    @Published private(set) var orphans: [ProcessRow] = []
    @Published var message: String?
    private var timer: Timer?
    private var refreshPending = false

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        do {
            let rows = try ProcessScanner.snapshot()
            let launchdJobs = try ProcessScanner.launchdJobPids()
            let located = { (row: ProcessRow) -> ProcessRow in
                var row = row
                row.workingDirectory = ProcessScanner.workingDirectory(of: row.pid)
                return row
            }
            sessions = rows.filter(\.isClaudeSession).map(located).sorted { $0.ageSeconds > $1.ageSeconds }
            orphans = rows.filter { ProcessScanner.isOrphan($0, user: NSUserName(), launchdJobs: launchdJobs) }.map(located)
                .sorted { $0.ageSeconds > $1.ageSeconds }
        } catch {
            message = "Lecture des processus impossible : \(error)"
        }
    }

    func stop(_ row: ProcessRow) {
        guard send(SIGTERM, to: row) else { return }
        DispatchQueue.global().async { [weak self] in
            Self.killIfStillRunning(row.pid)
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    func pause(_ row: ProcessRow) { send(SIGSTOP, to: row) }
    func resume(_ row: ProcessRow) { send(SIGCONT, to: row) }

    /// Stops the process, then starts the same command again in the same folder, detached like the original.
    // shortcut: the command comes from `ps`, so arguments lose their quoting and the original environment (PORT=…, NODE_ENV)
    // is replaced by the login shell's; fine for dev servers, read KERN_PROCARGS2 if a restart must keep them.
    func restart(_ row: ProcessRow) {
        let folder = row.workingDirectory.isEmpty ? NSHomeDirectory() : row.workingDirectory
        let log = NSHomeDirectory() + "/Library/Logs/ProcessBar-\(row.name).log"
        send(SIGTERM, to: row)
        DispatchQueue.global().async { [weak self] in
            Self.killIfStillRunning(row.pid)
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-lc", "cd \(quoted(folder)) && nohup \(row.command) > \(quoted(log)) 2>&1 &"]
            do {
                try shell.run()
                shell.waitUntilExit()
            } catch {
                Task { @MainActor in self?.message = "Relance de \(row.name) : \(error.localizedDescription)" }
            }
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    /// Some processes catch SIGTERM and keep running, so after 5 s they get SIGKILL.
    nonisolated static func killIfStillRunning(_ pid: Int32) {
        for _ in 0..<50 where kill(pid, 0) == 0 { usleep(100_000) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    /// A process that already exited (ESRCH) counts as sent: the row was only stale.
    @discardableResult
    private func send(_ signal: Int32, to row: ProcessRow) -> Bool {
        let sent = kill(row.pid, signal) == 0 || errno == ESRCH
        message = sent ? nil : "\(row.name) (\(row.pid)) : \(String(cString: strerror(errno)))"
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
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Claude")
            ForEach(model.sessions) { row in HoverRow { line(row) { confirmStop(row) } } }
            if !model.orphans.isEmpty {
                HStack {
                    header("Orphelins")
                    Spacer()
                    Button("Tout arrêter") { model.orphans.forEach { model.stop($0) } }
                        .buttonStyle(.borderless).font(.caption)
                }
                ForEach(model.orphans) { row in HoverRow { line(row) { model.stop(row) } } }
            }
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            Divider()
            HStack {
                Toggle("Au démarrage", isOn: $launchAtLogin)
                    .toggleStyle(.checkbox).font(.caption)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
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
                Text(title(row)).lineLimit(1)
                Text(row.summary()).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(row.ageSeconds.shortDuration).font(.caption).foregroundStyle(.secondary)
            if row.status == .stopped {
                IconButton(symbol: "play.circle.fill", help: "Reprendre", hover: .green) { model.resume(row) }
            } else if !row.isClaudeSession {
                // Pausing a terminal's foreground job hands the prompt back to the shell, which reads as a dead session.
                IconButton(symbol: "pause.circle.fill", help: "Mettre en pause", hover: .orange) { model.pause(row) }
            }
            if !row.isClaudeSession {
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

    private func title(_ row: ProcessRow) -> String {
        row.isClaudeSession ? "Claude" : row.name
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

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            model.message = "Démarrage automatique : \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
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
