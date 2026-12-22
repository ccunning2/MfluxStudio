import AppKit
import Foundation
import Observation

struct LoraEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var path: String
    var scale: Double = 1.0
}

/// Everything needed to reproduce a generation in the UI.
struct GenerationSettings: Codable, Hashable {
    var command: String
    var prompt: String
    var negativePrompt: String
    var values: [String: String]
    var loras: [LoraEntry]
    var initImagePath: String
    var initImageStrength: Double
}

struct HistoryItem: Codable, Hashable, Identifiable {
    var id = UUID()
    var path: String
    var date: Date
    var seed: Int?
    var duration: Double?
    var commandLine: String
    var settings: GenerationSettings

    var url: URL { URL(fileURLWithPath: path) }
}

struct JobRequest {
    var executable: URL
    var arguments: [String]
    var seeds: [Int]
    var outputDir: URL
    var stepwiseDir: URL?
    var settings: GenerationSettings
    var commandLine: String { Shell.commandLine(executable.lastPathComponent, arguments) }
}

@MainActor
@Observable
final class GenerationJob: Identifiable {
    enum State: Equatable { case queued, running, finished, failed(String), cancelled }

    let id = UUID()
    let request: JobRequest
    var state: State = .queued
    var phase = "Queued"
    var step = 0
    var totalSteps = 0
    var downloadFraction: Double?
    var eta: String?
    var savedURLs: [URL] = []
    var log: [String] = []
    var previewImage: NSImage?
    var startDate: Date?
    var endDate: Date?

    @ObservationIgnored var onImageSaved: ((URL, Int?) -> Void)?
    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var buffers: [Int: String] = [:]
    @ObservationIgnored private var lastLineWasProgress = false
    @ObservationIgnored private var previewTimer: Timer?
    @ObservationIgnored private var lastPreviewPath: String?
    @ObservationIgnored private var cancelRequested = false

    init(request: JobRequest) { self.request = request }

    var imageCount: Int { max(request.seeds.count, 1) }
    var isActive: Bool { state == .queued || state == .running }

    var fraction: Double? {
        if let d = downloadFraction { return d }
        guard totalSteps > 0 else { return nil }
        let perImage = Double(step) / Double(totalSteps)
        return min(1, (Double(savedURLs.count) + perImage) / Double(imageCount))
    }

    var elapsed: Duration? {
        guard let s = startDate else { return nil }
        return .seconds((endDate ?? Date()).timeIntervalSince(s))
    }

    // MARK: Lifecycle

    func start() {
        let p = Process()
        p.executableURL = request.executable
        p.arguments = request.arguments
        p.currentDirectoryURL = request.outputDir
        var env = ProcessInfo.processInfo.environment
        let bin = request.executable.deletingLastPathComponent().path
        env["PATH"] = "\(bin):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PYTHONUNBUFFERED"] = "1"
        env["TQDM_MININTERVAL"] = "0.2"
        p.environment = env

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        attach(out, stream: 1)
        attach(err, stream: 2)

        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor in self?.finish(status: status) }
        }

        log.append("$ " + request.commandLine)
        state = .running
        phase = "Loading model…"
        startDate = Date()
        do {
            try p.run()
            process = p
            startPreviewWatcher()
        } catch {
            state = .failed("Could not launch \(request.executable.path): \(error.localizedDescription)")
            endDate = Date()
            onFinish?()
        }
    }

    func cancel() {
        guard state == .running, let p = process else {
            if state == .queued { state = .cancelled; onFinish?() }
            return
        }
        cancelRequested = true
        phase = "Stopping…"
        p.interrupt() // SIGINT → KeyboardInterrupt, lets Python clean up
        let pid = p.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if p.isRunning { p.terminate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if p.isRunning { kill(pid, SIGKILL) } }
    }

    /// Used when the app quits: interrupt, give Python a moment, then make sure the child is gone.
    func terminateSynchronously() {
        guard let p = process, p.isRunning else { return }
        cancelRequested = true
        p.interrupt()
        let deadline = Date().addingTimeInterval(2)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }

    private func finish(status: Int32) {
        for stream in [1, 2] { if let rest = buffers[stream], !rest.isEmpty { handleSegment(rest) } }
        buffers = [:]
        previewTimer?.invalidate()
        previewTimer = nil
        endDate = Date()
        downloadFraction = nil
        if cancelRequested {
            state = .cancelled
            phase = "Stopped"
        } else if status == 0 {
            state = .finished
            phase = savedURLs.isEmpty ? "Finished (no image reported)" : "Done"
        } else {
            let errLine = log.last { l in
                l.localizedCaseInsensitiveContains("error") || l.localizedCaseInsensitiveContains("exception")
            } ?? log.last(where: { !$0.isEmpty }) ?? "exit code \(status)"
            state = .failed(errLine)
            phase = "Failed"
        }
        if let dir = request.stepwiseDir { try? FileManager.default.removeItem(at: dir) }
        onFinish?()
    }

    // MARK: Output parsing

    private func attach(_ pipe: Pipe, stream: Int) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.ingest(text, stream: stream) }
        }
    }

    private func ingest(_ text: String, stream: Int) {
        var buf = (buffers[stream] ?? "") + text
        while let idx = buf.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let seg = String(buf[..<idx])
            buf = String(buf[buf.index(after: idx)...])
            handleSegment(seg)
        }
        buffers[stream] = buf
    }

    private static let progressRegex = #/^(?<prefix>.*?)(?<pct>\d+)%\|[^|]*\|\s*(?<n>[\d.]+\w*)/(?<total>[\d.]+\w*)\s*\[(?<elapsed>[\d:]+)(?:<(?<eta>[\d:?]+))?/#

    private func handleSegment(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }

        if let m = try? Self.progressRegex.firstMatch(in: line) {
            let prefix = String(m.prefix).trimmingCharacters(in: CharacterSet(charactersIn: " :"))
            let pct = Double(m.pct) ?? 0
            if prefix.isEmpty, let n = Int(m.n), let total = Int(m.total) {
                downloadFraction = nil
                step = n
                totalSteps = total
                eta = m.eta.map(String.init).flatMap { $0.contains("?") ? nil : $0 }
                phase = n >= total ? "Decoding…" : "Denoising"
            } else {
                downloadFraction = pct >= 100 ? nil : pct / 100
                phase = prefix.isEmpty ? "Downloading…" : prefix
                eta = m.eta.map(String.init)
            }
            if lastLineWasProgress, !log.isEmpty { log[log.count - 1] = line } else { log.append(line) }
            lastLineWasProgress = true
            return
        }
        lastLineWasProgress = false
        log.append(line)
        if log.count > 2000 { log.removeFirst(log.count - 2000) }

        if let r = line.range(of: "Image saved successfully at: ") {
            var path = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !path.hasPrefix("/") { path = request.outputDir.appendingPathComponent(path).path }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if let sw = request.stepwiseDir, url.path.hasPrefix(sw.standardizedFileURL.path) { return }
            let index = savedURLs.count
            savedURLs.append(url)
            step = 0
            phase = savedURLs.count < imageCount ? "Next image…" : "Saving…"
            onImageSaved?(url, index < request.seeds.count ? request.seeds[index] : nil)
        } else if line.hasPrefix("Downloading") || line.contains("Fetching") {
            phase = "Downloading weights…"
        }
    }

    // MARK: Step previews

    private func startPreviewWatcher() {
        guard let dir = request.stepwiseDir else { return }
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollPreview(dir) }
        }
    }

    private func pollPreview(_ dir: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let newest = files
            .filter { $0.pathExtension == "png" && !$0.lastPathComponent.contains("composite") }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
        guard let newest, newest.path != lastPreviewPath,
              let img = NSImage(contentsOf: newest), img.isValid, img.representations.first?.pixelsWide ?? 0 > 0 else { return }
        lastPreviewPath = newest.path
        previewImage = img
    }
}
