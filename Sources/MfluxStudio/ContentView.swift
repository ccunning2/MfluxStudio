import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var showHistory = true

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            ControlsView()
                .navigationSplitViewColumnWidth(min: 320, ideal: 370, max: 520)
        } detail: {
            VStack(spacing: 0) {
                ViewerView()
                if state.showLog {
                    Divider()
                    LogView().frame(minHeight: 140, idealHeight: 220, maxHeight: 400)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        .inspector(isPresented: $showHistory) {
            HistoryView()
                .inspectorColumnWidth(min: 170, ideal: 250, max: 460)
        }
        .navigationTitle(state.spec?.shortName ?? "Mflux Studio")
        .navigationSubtitle(state.mfluxVersion.map { "mflux \($0)" } ?? "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if state.currentJob != nil {
                    Button { state.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .help("Stop (⌘.)")
                }
                Button { state.generate() } label: { Label("Generate", systemImage: "sparkles") }
                    .disabled(!state.validationIssues.isEmpty)
                    .help("Generate (⌘↩)")
                Button { state.showLog.toggle() } label: { Label("Log", systemImage: "terminal") }
                    .help("Show log (⌘L)")
                Button { showHistory.toggle() } label: { Label("History", systemImage: "sidebar.trailing") }
                    .help("Toggle history")
            }
        }
    }
}

// MARK: - Viewer

struct ViewerView: View {
    @Environment(AppState.self) private var state
    @State private var fullImage: NSImage?
    @State private var showLiveOverSelection = true

    private var job: GenerationJob? { state.currentJob }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                canvas
            }
            .overlay(alignment: .bottom) {
                if let job { ProgressPanel(job: job).padding(16) }
                else if let last = state.lastJob, case .failed(let msg) = last.state { FailureBanner(message: msg).padding(16) }
            }
            if let item = state.selectedHistoryItem, job == nil || job?.previewImage == nil {
                Divider()
                InfoBar(item: item)
            }
        }
        .task(id: state.selectedHistoryItem?.path) {
            guard let path = state.selectedHistoryItem?.path else { fullImage = nil; return }
            fullImage = await Task.detached { NSImage(contentsOfFile: path) }.value
        }
    }

    @ViewBuilder private var canvas: some View {
        if let preview = job?.previewImage {
            Image(nsImage: preview).resizable().interpolation(.high).scaledToFit().padding(20)
                .shadow(radius: 8)
        } else if let item = state.selectedHistoryItem, let img = fullImage {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit().padding(20)
                .shadow(radius: 8)
                .onDrag { NSItemProvider(object: item.url as NSURL) }
                .contextMenu { HistoryContextMenu(item: item) }
        } else if job != nil {
            VStack(spacing: 8) {
                ProgressView().controlSize(.large)
                Text(job?.phase ?? "").foregroundStyle(.secondary)
            }
        } else {
            ContentUnavailableView("No image yet", systemImage: "photo.on.rectangle.angled",
                                   description: Text("Write a prompt and press ⌘↩ to generate."))
        }
    }
}

struct ProgressPanel: View {
    @Environment(AppState.self) private var state
    let job: GenerationJob

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(job.phase).font(.headline)
                    Spacer()
                    if job.totalSteps > 0, job.downloadFraction == nil {
                        Text("Step \(job.step)/\(job.totalSteps)").monospacedDigit()
                    }
                    if job.imageCount > 1 {
                        Text("· Image \(min(job.savedURLs.count + 1, job.imageCount)) of \(job.imageCount)").monospacedDigit()
                    }
                }
                if let f = job.fraction { ProgressView(value: f) } else { ProgressView().progressViewStyle(.linear) }
                HStack {
                    if let e = job.elapsed { Text("Elapsed \(e.short)") }
                    if let eta = job.eta { Text("· ETA \(eta)") }
                    if state.queuedCount > 0 { Text("· \(state.queuedCount) queued") }
                    Spacer()
                    Button("Stop", role: .destructive) { job.cancel() }.controlSize(.small)
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .lineLimit(1)
        .padding(12)
        .frame(minWidth: 0, maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct FailureBanner: View {
    @Environment(AppState.self) private var state
    let message: String

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(message).lineLimit(3).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Button("Log") { state.showLog = true }
            Button { state.lastJob = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(12)
        .frame(minWidth: 0, maxWidth: 620)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct InfoBar: View {
    @Environment(AppState.self) private var state
    let item: HistoryItem

    // Everything here must be able to shrink to any width: the detail column can be narrow
    // (sidebar + inspector open), and content wider than the column sends AppKit into a
    // constraint-update loop while a job streams updates.
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.settings.prompt.isEmpty ? "(no prompt)" : item.settings.prompt)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Text(details)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)
            HStack(spacing: 2) {
                icon("arrow.uturn.backward", "Reuse settings (new random seed)") { state.reuse(item, includeSeed: false) }
                icon("dice", "Reuse settings and seed") { state.reuse(item, includeSeed: true) }
                icon("photo.badge.arrow.down", "Use as input image") { state.useAsInput(item.url) }
                icon("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: 64)
        .clipped()
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var details: String {
        var parts: [String] = [state.commands.first { $0.command == item.settings.command }?.shortName ?? item.settings.command]
        if let m = item.settings.values["--model"], !m.isEmpty { parts.append(m) }
        if let s = item.seed { parts.append("seed \(s)") }
        if let size = imagePixelSize(item.url) { parts.append("\(Int(size.width))×\(Int(size.height))") }
        if let d = item.duration { parts.append(Duration.seconds(d).short) }
        parts.append(item.date.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).frame(width: 26, height: 26) }
            .buttonStyle(.borderless)
            .help(help)
    }
}

// MARK: - History

struct HistoryView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            if state.history.isEmpty {
                ContentUnavailableView("No history", systemImage: "photo.stack",
                                       description: Text("Generated images appear here."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
                        ForEach(state.history) { item in
                            Thumbnail(url: item.url)
                                .frame(minWidth: 0, maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.accentColor, lineWidth: state.selectedHistoryID == item.id ? 3 : 0))
                                .contentShape(Rectangle())
                                .onTapGesture { state.selectedHistoryID = item.id }
                                .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
                                .onDrag { NSItemProvider(object: item.url as NSURL) }
                                .contextMenu { HistoryContextMenu(item: item) }
                                .help(item.settings.prompt)
                        }
                    }
                    .padding(8)
                }
            }
            Divider()
            HStack {
                Text("\(state.history.count) images").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    let dir = (state.outputDir as NSString).expandingTildeInPath
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: dir))
                } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Open output folder")
            }
            .padding(8)
        }
    }
}

struct HistoryContextMenu: View {
    @Environment(AppState.self) private var state
    let item: HistoryItem

    var body: some View {
        Button("Reuse Settings") { state.reuse(item, includeSeed: false) }
        Button("Reuse Settings and Seed") { state.reuse(item, includeSeed: true) }
        Button("Use as Input Image") { state.useAsInput(item.url) }
        Divider()
        Button("Open") { NSWorkspace.shared.open(item.url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Button("Copy Image") {
            NSPasteboard.general.clearContents()
            if let img = NSImage(contentsOf: item.url) { NSPasteboard.general.writeObjects([img, item.url as NSURL]) }
        }
        Button("Copy Prompt") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.settings.prompt, forType: .string)
        }
        Button("Copy Command Line") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.commandLine, forType: .string)
        }
        Divider()
        Button("Remove from History") { state.delete(item, trashFile: false) }
        Button("Move to Trash", role: .destructive) { state.delete(item, trashFile: true) }
    }
}

// MARK: - Log

struct LogView: View {
    @Environment(AppState.self) private var state

    private var job: GenerationJob? { state.currentJob ?? state.lastJob }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Log").font(.headline)
                if let job { Text(job.request.settings.command).foregroundStyle(.secondary) }
                Spacer()
                Button("Copy Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job?.request.commandLine ?? state.commandPreview, forType: .string)
                }
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job?.log.joined(separator: "\n") ?? "", forType: .string)
                }
                .disabled(job == nil)
                Button { state.showLog = false } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let lines = job?.log ?? ["$ " + state.commandPreview]
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(lineColor(line))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(8)
                }
                .onChange(of: job?.log.count) { _, n in
                    if let n, n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func lineColor(_ line: String) -> Color {
        if line.hasPrefix("$ ") { return .accentColor }
        if line.localizedCaseInsensitiveContains("error") || line.contains("Traceback") { return .red }
        if line.hasPrefix("WARNING") || line.hasPrefix("W1") { return .orange }
        return .primary
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @AppStorage(DefaultsKey.binDir) private var binDir = ""
    @AppStorage(DefaultsKey.outputDir) private var outputDir = Paths.defaultOutputDir

    var body: some View {
        Form {
            Section {
                LabeledContent("mflux bin folder") {
                    HStack {
                        TextField("", text: $binDir, prompt: Text("~/.local/bin"))
                        Button("Choose…") { if let u = chooseFolder(start: binDir) { binDir = u.path } }
                        Button("Detect") { if let d = Paths.detectBinDir() { binDir = d } }
                    }
                }
                let ok = FileManager.default.isExecutableFile(atPath: "\(binDir)/mflux-generate")
                Label(ok ? "Found mflux-generate" : "mflux-generate not found here",
                      systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(ok ? .green : .red).font(.caption)
            } footer: {
                Text("Folder containing mflux-generate, mflux-capabilities, …  Install with `uv tool install mflux`.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Output folder") {
                    HStack {
                        TextField("", text: $outputDir)
                        Button("Choose…") { if let u = chooseFolder(start: outputDir) { outputDir = u.path } }
                    }
                }
            }
            Section {
                LabeledContent("mflux version", value: state.mfluxVersion ?? "unknown")
                LabeledContent("Pipelines", value: "\(state.commands.count)")
                HStack {
                    Button("Reload Capabilities") { state.loadCapabilities(refresh: true) }
                    if state.capabilitiesStatus == .loading { ProgressView().controlSize(.small) }
                    if case .failed(let m) = state.capabilitiesStatus { Text(m).foregroundStyle(.red).font(.caption) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}
