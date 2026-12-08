import ServiceManagement
import SwiftUI

struct ProcessList: View {
    @ObservedObject var model: ProcessModel
    @State private var armedStop: Int32?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage("dockerExpanded") private var dockerExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            section("Agents", rows: model.agents) { row in
                line(row, showsStatus: true) { confirmStop(row) }
                    .padding(.leading, row.parentAgent == nil ? 0 : 16)
                ForEach(row.subagents) { subagentLine($0, of: row) }
            }
            section("Commands", rows: model.commands) { row in
                line(row) { confirmStop(row) }
            }
            section("Orphans", rows: model.orphans, alert: true) { row in
                line(row) { model.stop(row) }
            }
            if firstSection == nil {
                HStack {
                    Text("Nothing running").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    Spacer()
                    versionLabel
                }
                .padding(12)
                Divider()
            }
            dockerSection
            ForEach([model.scanError, model.message].compactMap { $0 }, id: \.self) { problem in
                Text(problem).font(.system(size: 10.5)).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            updateLine
            footer
        }
        .frame(width: 300)
        .background(GeometryReader { RoundedWindow(radius: 12, contentHeight: $0.size.height) })
        // The MenuBarExtra keeps this view alive between openings, so onAppear/onDisappear only fire once;
        // the window becoming and resigning key is what tracks the panel.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in model.panelOpened() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in model.panelClosed() }
    }

    @ViewBuilder
    private func section(
        _ title: String, rows: [ProcessRow], alert: Bool = false,
        @ViewBuilder row: @escaping (ProcessRow) -> some View
    ) -> some View {
        if !rows.isEmpty {
            HStack(spacing: 6) {
                header(title, count: rows.count, alert: alert)
                Spacer()
                if title == firstSection { versionLabel }
                if alert {
                    Button("Stop all") { rows.forEach { model.stop($0) } }
                        .buttonStyle(.borderless).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 3, trailing: 12))
            ForEach(rows) { item in
                if item.id != rows.first?.id { Divider().padding(.horizontal, 12).opacity(0.6) }
                row(item)
            }
            Divider()
        }
    }

    /// The version sits in the top header, whichever section comes first.
    private var firstSection: String? {
        !model.agents.isEmpty ? "Agents" : !model.commands.isEmpty ? "Commands" : !model.orphans.isEmpty ? "Orphans" : nil
    }

    @ViewBuilder
    private var versionLabel: some View {
        if let commit = Updater.installed?.commit {
            Text(commit.prefix(7)).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.tertiary)
                .help("ProcessBar version")
        }
    }

    private func header(_ title: String, count: Int, alert: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            Text(String(count))
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(alert ? Color.red : Color.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(alert ? Color.red.opacity(0.1) : Color.primary.opacity(0.08)))
        }
    }

    @ViewBuilder
    private var dockerSection: some View {
        if model.engine != .missing {
            Button {
                dockerExpanded.toggle()
                if dockerExpanded { model.refreshDocker() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(dockerExpanded ? 90 : 0))
                    header("Docker", count: model.containers.filter(\.isRunning).count)
                    Spacer()
                    switch model.engine {
                    case .stopped:
                        Text(Docker.colima == nil ? "Docker not running" : "Colima stopped").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    case .switching: ProgressView().controlSize(.mini)
                    case .running, .missing: EmptyView()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(EdgeInsets(top: 10, leading: 12, bottom: dockerExpanded && !model.containers.isEmpty ? 3 : 10, trailing: 12))
            if dockerExpanded {
                ForEach(model.containers) { container in
                    if container.id != model.containers.first?.id { Divider().padding(.horizontal, 12).opacity(0.6) }
                    containerLine(container)
                }
            }
            Divider()
        }
    }

    private func containerLine(_ container: Container) -> some View {
        HStack(spacing: 9) {
            Circle().fill(container.isRunning ? Color.green : Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(container.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                HStack(spacing: 8) {
                    Text(container.image + " · " + container.status).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    portLinks(container.ports)
                }
            }
            HStack(spacing: 0) {
                if container.isRunning {
                    IconButton(symbol: "arrow.clockwise", help: "Restart", hover: .blue) { model.perform("restart", on: container) }
                    IconButton(symbol: "stop.fill", help: "Stop", hover: .red) { model.perform("stop", on: container) }
                } else {
                    IconButton(symbol: "play.fill", help: "Start", hover: .green) { model.perform("start", on: container) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .contentShape(Rectangle())
        .contextMenu { containerMenu(container) }
    }

    @ViewBuilder
    private func containerMenu(_ container: Container) -> some View {
        ForEach(container.ports, id: \.self) { port in
            Button("Open localhost:" + String(port)) { NSWorkspace.shared.open(URL(string: "http://localhost:\(port)")!) }
        }
        if !container.ports.isEmpty { Divider() }
        if container.isRunning {
            Button("Restart") { model.perform("restart", on: container) }
            Button("Stop") { model.perform("stop", on: container) }
        } else {
            Button("Start") { model.perform("start", on: container) }
        }
        Divider()
        Button("Show Logs") {
            model.openInTerminal(["logs", "--follow", "--tail", "200", container.id], of: container, title: "logs " + container.name)
        }
        if container.isRunning {
            Button("Open Shell") {
                model.openInTerminal(["exec", "-it", container.id, "sh"], of: container, title: "shell " + container.name)
            }
        }
        if let compose = container.compose {
            Divider()
            Button("Rebuild " + compose.service) {
                model.openInTerminal(compose.arguments + ["up", "--detach", "--build", compose.service], of: container,
                                     title: "rebuild " + compose.service, keepOpen: true)
            }
            Button("Rebuild Project " + compose.project) {
                model.openInTerminal(compose.arguments + ["up", "--detach", "--build"], of: container,
                                     title: "rebuild " + compose.project, keepOpen: true)
            }
            Button("Stop Project " + compose.project) {
                model.openInTerminal(compose.arguments + ["stop"], of: container, title: "stop " + compose.project)
            }
        }
        Divider()
        Button("Copy Name") { copy(container.name) }
        Button("Copy ID") { copy(container.id) }
        if !container.isRunning {
            Divider()
            Button("Remove", role: .destructive) { model.perform("rm", on: container) }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func portLinks(_ ports: [Int]) -> some View {
        HStack(spacing: 6) {
            ForEach(ports, id: \.self) { port in
                // `String(port)`: interpolating into the title would localise it to `:5'173`.
                Link(":" + String(port), destination: URL(string: "http://localhost:\(port)")!)
                    .font(.system(size: 10, design: .monospaced))
                    .help("Open http://localhost:\(port)")
            }
        }
    }

    /// Sub-agents live inside their session's process: nothing to stop on their own, a click goes to the session.
    private func subagentLine(_ subagent: Subagent, of session: ProcessRow) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            Text(subagent.description).font(.system(size: 11.5)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let name = subagent.model {
                Text(name).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 28 + CGFloat(max(0, (subagent.spawnDepth ?? 1) - 1)) * 14)
        .padding(.trailing, 12).padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture { model.reveal(session) }
        .help("Sub-agent of \(session.title)")
    }

    private func line(_ row: ProcessRow, showsStatus: Bool = false, stop: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Circle().fill(showsStatus ? color(row.status) : .clear).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(row.ageSeconds.shortDuration).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    if row.gitRoot != nil {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary).help("Git repository")
                    }
                    Text(row.summary()).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !row.isAgentSession { portLinks(row.ports) }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if hasWindow(row) { model.reveal(row) } }
            HStack(spacing: 0) {
                if row.status == .stopped {
                    IconButton(symbol: "play.fill", help: "Resume", hover: .green) { model.resume(row) }
                } else if canPause(row) {
                    IconButton(symbol: "pause.fill", help: "Pause", hover: .orange) { model.pause(row) }
                }
                if canRestart(row) {
                    IconButton(symbol: "arrow.clockwise", help: "Restart", hover: .blue) { model.restart(row) }
                }
                if armedStop == row.pid {
                    Button("Stop?", role: .destructive, action: stop)
                        .buttonStyle(.borderless).foregroundStyle(.red).font(.system(size: 10.5, weight: .semibold))
                } else {
                    IconButton(symbol: "stop.fill", help: "Stop", hover: .red, action: stop)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .help("\(label(row.status)) · PID \(row.pid) · \(Int(row.cpuPercent))% CPU · \(row.memoryKB / 1024) MB\n\(row.command)")
    }

    @ViewBuilder
    private var updateLine: some View {
        if let update = model.update {
            HStack(spacing: 6) {
                switch update {
                case .available(let commit):
                    Text("Update available · " + commit.prefix(7))
                    Spacer()
                    Button("Update", action: model.installUpdate).controlSize(.small)
                case .installing:
                    ProgressView().controlSize(.mini)
                    Text("Updating, the app restarts when done…")
                    Spacer()
                case .failed:
                    Text("Update failed").foregroundStyle(.red)
                    Spacer()
                    Button("Log") { NSWorkspace.shared.open(URL(fileURLWithPath: Updater.log)) }.controlSize(.small)
                    Button("Retry", action: model.checkForUpdate).controlSize(.small)
                case .updated(let commit):
                    Text("Updated to " + commit.prefix(7))
                    Spacer()
                }
            }
            .font(.system(size: 10.5)).foregroundStyle(.secondary)
            .padding(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 10))
            Divider()
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Launch at login", isOn: $launchAtLogin)
                .toggleStyle(.checkbox).font(.system(size: 11))
                .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
            Spacer()
            HStack(spacing: 2) {
                if Docker.colima != nil { colimaButton }
                IconButton(symbol: "arrow.clockwise", help: "Refresh", hover: .primary, size: 22, action: model.refresh)
                IconButton(symbol: "power", help: "Quit", hover: .primary, size: 22) { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 10))
    }

    @ViewBuilder
    private var colimaButton: some View {
        switch model.engine {
        case .running:
            IconButton(symbol: "shippingbox.fill", help: "Stop Colima", hover: .red, size: 22) { model.setColima(running: false) }
        case .stopped:
            IconButton(symbol: "shippingbox", help: "Start Colima", hover: .green, size: 22) { model.setColima(running: true) }
        case .switching:
            ProgressView().controlSize(.mini).frame(width: 22, height: 22)
        case .missing:
            EmptyView()
        }
    }

    /// Processes with a terminal, or run by an agent from one, can bring that terminal back.
    private func hasWindow(_ row: ProcessRow) -> Bool {
        row.tty != "??" || row.launchedBy != nil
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

    /// Pausing a terminal's foreground job hands the prompt back to the shell, which reads as a dead session.
    private func canPause(_ row: ProcessRow) -> Bool {
        row.isDetached && !row.isAgentSession
    }

    /// A restarted command runs under launchd, so anything not already orphaned would turn into an orphan.
    private func canRestart(_ row: ProcessRow) -> Bool {
        row.parentPid == 1 && !row.isAgentSession && row.relaunchesAsIs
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
        case .active: "Working"
        case .waiting: "Waiting"
        case .stopped: "Stopped, still alive"
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            model.message = "Launch at login: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Grey at rest; on hover the glyph takes its colour over a faint tint of it.
struct IconButton: View {
    let symbol: String
    let help: String
    let hover: Color
    var size: CGFloat = 21
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size == 21 ? 10 : 12, weight: .semibold))
                .foregroundStyle(hovering ? hover : .secondary)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover.opacity(hovering ? 0.14 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The MenuBarExtra panel ignores SwiftUI shapes, so its corners are rounded on the AppKit side.
/// It also grows with its content but never shrinks while open, so the window follows `contentHeight`.
struct RoundedWindow: NSViewRepresentable {
    let radius: CGFloat
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> NSView { WindowHook(radius: radius) }
    func updateNSView(_ view: NSView, context: Context) { (view as? WindowHook)?.fit(contentHeight) }

    private final class WindowHook: NSView {
        /// Keeps the top edge under the menu bar, like the panel does when it grows.
        func fit(_ height: CGFloat) {
            guard let window, height > 0 else { return }
            var frame = window.frame
            let extra = height - window.contentRect(forFrameRect: frame).height
            guard abs(extra) > 0.5 else { return }
            let top = frame.maxY
            frame.size.height += extra
            frame.origin.y = top - frame.size.height
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }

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
