import AppKit
import Foundation
import Observation
import SwiftUI

enum DefaultsKey {
    static let binDir = "binDir"
    static let outputDir = "outputDir"
}

private struct PersistedState: Codable {
    var selectedCommand: String
    var prompt: String
    var negativePrompt: String
    var values: [String: [String: String]]
    var loras: [LoraEntry]
    var initImagePath: String
    var initImageStrength: Double
    var randomSeed: Bool
    var seedText: String
    var batchCount: Int
    var livePreview: Bool
}

@MainActor
@Observable
final class AppState {
    enum LoadStatus: Equatable { case idle, loading, failed(String) }

    // Capabilities
    var commands: [CommandSpec] = []
    var mfluxVersion: String?
    var capabilitiesStatus: LoadStatus = .idle

    // Form
    var selectedCommand = "mflux-generate"
    var prompt = ""
    var negativePrompt = ""
    var values: [String: [String: String]] = ["mflux-generate": ["--model": "schnell", "--quantize": "4", "--width": "1024", "--height": "1024", "--steps": "4"]]
    var loras: [LoraEntry] = []
    var initImagePath = ""
    var initImageStrength = 0.4
    var randomSeed = true
    var seedText = ""
    var batchCount = 1
    var livePreview = false

    // Jobs & history
    var jobs: [GenerationJob] = []
    var lastJob: GenerationJob?
    var history: [HistoryItem] = []
    var selectedHistoryID: UUID?
    var showLog = false

    init() {
        loadState()
        loadHistory()
        if UserDefaults.standard.string(forKey: DefaultsKey.binDir) == nil, let dir = Paths.detectBinDir() {
            UserDefaults.standard.set(dir, forKey: DefaultsKey.binDir)
        }
        loadCapabilities(refresh: false)
    }

    var binDir: String { UserDefaults.standard.string(forKey: DefaultsKey.binDir) ?? "" }
    var outputDir: String { UserDefaults.standard.string(forKey: DefaultsKey.outputDir) ?? Paths.defaultOutputDir }

    var spec: CommandSpec? { commands.first { $0.command == selectedCommand } }
    var currentJob: GenerationJob? { jobs.first { $0.state == .running } }
    var queuedCount: Int { jobs.filter { $0.state == .queued }.count }
    var selectedHistoryItem: HistoryItem? { history.first { $0.id == selectedHistoryID } }

    // MARK: Capabilities

    func loadCapabilities(refresh: Bool) {
        if !refresh, let data = try? Data(contentsOf: Paths.capabilitiesCache), apply(capabilitiesData: data) {
            // Have a cache; refresh quietly in the background so new mflux versions show up.
            fetchCapabilities(quiet: true)
            return
        }
        fetchCapabilities(quiet: false)
    }

    private func fetchCapabilities(quiet: Bool) {
        let exe = URL(fileURLWithPath: binDir).appendingPathComponent("mflux-capabilities")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else {
            if !quiet || commands.isEmpty { capabilitiesStatus = .failed("Couldn't find mflux-capabilities in “\(binDir)”. Set the mflux bin folder in Settings (⌘,).") }
            return
        }
        if !quiet { capabilitiesStatus = .loading }
        Task.detached {
            let p = Process()
            p.executableURL = exe
            p.arguments = ["--format", "json"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            var data = Data()
            var failure: String?
            do {
                try p.run()
                data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus != 0 { failure = "mflux-capabilities exited with \(p.terminationStatus)" }
            } catch { failure = error.localizedDescription }
            let result = data, err = failure
            await MainActor.run {
                if let err {
                    if !quiet || self.commands.isEmpty { self.capabilitiesStatus = .failed(err) }
                } else if self.apply(capabilitiesData: result) {
                    try? result.write(to: Paths.capabilitiesCache)
                } else if !quiet || self.commands.isEmpty {
                    self.capabilitiesStatus = .failed("Couldn't parse mflux-capabilities output.")
                }
            }
        }
    }

    @discardableResult
    private func apply(capabilitiesData data: Data) -> Bool {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        guard let file = try? dec.decode(CapabilitiesFile.self, from: data), !file.commands.isEmpty else { return false }
        commands = file.commands.sorted { a, b in
            a.group == b.group ? a.shortName.localizedStandardCompare(b.shortName) == .orderedAscending
                : CommandSpec.Group.allCases.firstIndex(of: a.group)! < CommandSpec.Group.allCases.firstIndex(of: b.group)!
        }
        mfluxVersion = file.mfluxVersion
        capabilitiesStatus = .idle
        if spec == nil { selectedCommand = commands.first { $0.command == "mflux-generate" }?.command ?? commands[0].command }
        return true
    }

    // MARK: Form values

    func value(_ flag: String) -> String { values[selectedCommand]?[flag] ?? "" }

    func binding(_ flag: String) -> Binding<String> {
        Binding(get: { self.value(flag) },
                set: { self.values[self.selectedCommand, default: [:]][flag] = $0 })
    }

    func selectCommand(_ command: String) {
        selectedCommand = command
        // Seed sensible size defaults the first time a text-to-image command is used.
        if values[command] == nil, let s = spec, !s.sizeDefaultsToSource, s.option("--width") != nil {
            values[command] = ["--width": "1024", "--height": "1024"]
        }
    }

    // MARK: Model ⇄ pipeline compatibility

    private var familyCores: Set<String> { Set(commands.map { ModelFamily.core(ofCommand: $0.command) }) }
    var builtinModels: [String] { commands.first { !$0.modelSuggestions.isEmpty }?.modelSuggestions ?? [] }

    /// nil when the model isn't a known built-in name (HF repo, local path, alias…): don't judge those.
    func command(_ c: CommandSpec, accepts model: String) -> Bool? {
        let m = model.trimmingCharacters(in: .whitespaces)
        guard !m.isEmpty, builtinModels.contains(m), let fam = ModelFamily.family(ofModel: m, cores: familyCores) else { return nil }
        return ModelFamily.accepts(commandCore: ModelFamily.core(ofCommand: c.command), modelFamily: fam)
    }

    /// Best pipeline for a model: its own family, preferring the same kind as the current pipeline.
    func pipeline(for model: String) -> CommandSpec? {
        guard let fam = ModelFamily.family(ofModel: model, cores: familyCores) else { return nil }
        let exact = commands.filter { ModelFamily.core(ofCommand: $0.command) == fam && $0.option("--model") != nil }
        let pool = exact.isEmpty ? commands.filter { command($0, accepts: model) == true && $0.option("--model") != nil } : exact
        let group = spec?.group ?? .textToImage
        return pool.first { $0.group == group } ?? pool.first { $0.group == .textToImage } ?? pool.first
    }

    /// The selected model is a built-in that belongs to a different pipeline.
    var modelMismatch: (model: String, target: CommandSpec?)? {
        guard let spec, spec.option("--model") != nil else { return nil }
        let m = value("--model").trimmingCharacters(in: .whitespaces)
        guard command(spec, accepts: m) == false else { return nil }
        return (m, pipeline(for: m))
    }

    /// Switch to the pipeline that runs `model`, carrying over the shared settings.
    func switchPipeline(toRunModel model: String) {
        guard let target = pipeline(for: model) else { return }
        let carried = values[selectedCommand] ?? [:]
        if target.command != selectedCommand { selectCommand(target.command) }
        for f in ["--quantize", "--width", "--height"] where target.option(f) != nil {
            if let v = carried[f], !v.isEmpty { values[target.command, default: [:]][f] = v }
        }
        // Steps/guidance stay per-pipeline: defaults differ a lot between model families.
        values[target.command, default: [:]]["--model"] = model
    }

    var validationIssues: [String] {
        guard let spec else { return ["No command selected"] }
        var issues: [String] = []
        if let mm = modelMismatch {
            issues.append("“\(mm.model)” doesn't run in \(spec.shortName)" + (mm.target.map { " — use \($0.shortName)" } ?? ""))
        }
        if !FileManager.default.isExecutableFile(atPath: executableURL(for: spec).path) {
            issues.append("\(spec.command) not found in \(binDir)")
        }
        if spec.promptRequired || spec.option("--prompt") != nil && spec.group == .textToImage,
           prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("Enter a prompt")
        }
        for o in spec.options where o.required == true && o.isUsable && o.flag != "--prompt" {
            if value(o.flag).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("\(o.label) is required") }
        }
        return issues
    }

    private func executableURL(for spec: CommandSpec) -> URL {
        URL(fileURLWithPath: binDir).appendingPathComponent(spec.command)
    }

    // MARK: Building a job

    func resolvedSeeds() -> [Int] {
        let count = max(1, batchCount)
        if randomSeed || seedText.trimmingCharacters(in: .whitespaces).isEmpty {
            return (0..<count).map { _ in Int.random(in: 0..<1_000_000_000) }
        }
        let parsed = seedText.split(whereSeparator: { " ,".contains($0) }).compactMap { Int($0) }
        guard let first = parsed.first else { return (0..<count).map { _ in Int.random(in: 0..<1_000_000_000) } }
        if parsed.count >= count { return parsed }
        return parsed + (parsed.count..<count).map { first + $0 }
    }

    func makeRequest(seeds: [Int]? = nil) -> JobRequest? {
        guard let spec else { return nil }
        let vals = values[spec.command] ?? [:]
        let seeds = seeds ?? resolvedSeeds()
        var args: [String] = []
        func v(_ f: String) -> String { (vals[f] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

        if spec.option("--prompt") != nil, !prompt.isEmpty { args += ["--prompt", prompt] }
        if spec.option("--negative-prompt") != nil, !negativePrompt.trimmingCharacters(in: .whitespaces).isEmpty {
            args += ["--negative-prompt", negativePrompt]
        }
        for f in ["--model", "--quantize", "--width", "--height", "--steps", "--guidance"] where spec.option(f) != nil && !v(f).isEmpty {
            args += [f, v(f)]
        }
        if spec.option("--image") != nil, !initImagePath.isEmpty {
            args += ["--image", initImagePath, String(format: "%.2f", initImageStrength)]
        }
        if spec.option("--lora") != nil {
            for l in loras where !l.path.isEmpty { args += ["--lora", l.path, String(format: "%.2f", l.scale)] }
        }
        for o in spec.imageOptions + spec.advancedOptions {
            let raw = v(o.flag)
            guard !raw.isEmpty else { continue }
            switch o.kind {
            case .toggle:
                if raw == "true", !o.defaultBool { args.append(o.flag) }
            case .triState(let neg):
                if raw == "on" { args.append(o.flag) } else if raw == "off" { args.append(neg) }
            case .image(let multi) where multi:
                args.append(o.flag)
                args += raw.split(separator: "\n").map(String.init)
            case .number(_, true), .text(true):
                args.append(o.flag)
                args += raw.split(whereSeparator: \.isWhitespace).map(String.init)
            default:
                args += [o.flag, raw]
            }
        }

        if spec.option("--seed") != nil { args += ["--seed"] + seeds.map(String.init) }

        let outDir = URL(fileURLWithPath: (outputDir as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let stamp = Self.stampFormatter.string(from: Date())
        // mflux appends "_seed_{seed}" itself when given several seeds; add it ourselves for one seed
        // so file names look the same either way.
        let name = spec.option("--seed") != nil && seeds.count == 1 ? "\(stamp)_seed_{seed}.png" : "\(stamp).png"
        args += ["--output", outDir.appendingPathComponent(name).path]

        var stepwise: URL?
        if livePreview, spec.option("--stepwise-image-output-dir") != nil {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mflux-steps-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            args += ["--stepwise-image-output-dir", dir.path]
            stepwise = dir
        }

        let settings = GenerationSettings(command: spec.command, prompt: prompt, negativePrompt: negativePrompt,
                                          values: vals, loras: loras, initImagePath: initImagePath,
                                          initImageStrength: initImageStrength)
        return JobRequest(executable: executableURL(for: spec), arguments: args,
                          seeds: spec.option("--seed") != nil ? seeds : [],
                          outputDir: outDir, stepwiseDir: stepwise, settings: settings)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    var commandPreview: String { makeRequest(seeds: randomSeed ? [0] : resolvedSeeds())?.commandLine ?? "" }

    // MARK: Queue

    func generate() {
        guard validationIssues.isEmpty, let req = makeRequest() else { return }
        saveState()
        let job = GenerationJob(request: req)
        job.onImageSaved = { [weak self, weak job] url, seed in
            guard let self, let job else { return }
            let item = HistoryItem(path: url.path, date: Date(), seed: seed,
                                   duration: job.startDate.map { Date().timeIntervalSince($0) },
                                   commandLine: job.request.commandLine, settings: job.request.settings)
            ThumbnailCache.shared.invalidate(url)
            self.history.insert(item, at: 0)
            self.selectedHistoryID = item.id
            self.saveHistory()
        }
        job.onFinish = { [weak self, weak job] in
            guard let self, let job else { return }
            self.jobs.removeAll { $0.id == job.id }
            self.lastJob = job
            if case .failed = job.state { self.showLog = true }
            self.startNext()
        }
        jobs.append(job)
        startNext()
    }

    private func startNext() {
        guard currentJob == nil, let next = jobs.first(where: { $0.state == .queued }) else { return }
        lastJob = next
        next.start()
    }

    func stop() { currentJob?.cancel() }

    func terminateAllForQuit() {
        currentJob?.terminateSynchronously()
    }

    func cancelAll() {
        for j in jobs where j.state == .queued { j.cancel() }
        currentJob?.cancel()
    }

    // MARK: History

    func reuse(_ item: HistoryItem, includeSeed: Bool) {
        let s = item.settings
        if commands.contains(where: { $0.command == s.command }) { selectedCommand = s.command }
        prompt = s.prompt
        negativePrompt = s.negativePrompt
        values[s.command] = s.values
        loras = s.loras
        initImagePath = s.initImagePath
        initImageStrength = s.initImageStrength
        if includeSeed, let seed = item.seed {
            randomSeed = false
            seedText = String(seed)
            batchCount = 1
        }
    }

    func useAsInput(_ url: URL) {
        guard let spec else { return }
        if spec.option("--image") != nil {
            initImagePath = url.path
        } else if let o = spec.imageOptions.first {
            let b = binding(o.flag)
            if o.isMulti, !b.wrappedValue.isEmpty { b.wrappedValue += "\n" + url.path } else { b.wrappedValue = url.path }
        } else {
            NSSound.beep()
        }
    }

    func delete(_ item: HistoryItem, trashFile: Bool) {
        if trashFile { try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil) }
        if let i = history.firstIndex(of: item) {
            history.remove(at: i)
            if selectedHistoryID == item.id { selectedHistoryID = history.indices.contains(i) ? history[i].id : history.last?.id }
        }
        saveHistory()
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: Paths.historyFile),
              let items = try? JSONDecoder().decode([HistoryItem].self, from: data) else { return }
        history = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        selectedHistoryID = history.first?.id
    }

    func saveHistory() {
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: Paths.historyFile, options: .atomic) }
    }

    // MARK: Persisted form state

    private func loadState() {
        guard let data = try? Data(contentsOf: Paths.stateFile),
              let s = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        selectedCommand = s.selectedCommand
        prompt = s.prompt
        negativePrompt = s.negativePrompt
        values = s.values
        loras = s.loras
        initImagePath = s.initImagePath
        initImageStrength = s.initImageStrength
        randomSeed = s.randomSeed
        seedText = s.seedText
        batchCount = s.batchCount
        livePreview = s.livePreview
    }

    func saveState() {
        let s = PersistedState(selectedCommand: selectedCommand, prompt: prompt, negativePrompt: negativePrompt,
                               values: values, loras: loras, initImagePath: initImagePath,
                               initImageStrength: initImageStrength, randomSeed: randomSeed, seedText: seedText,
                               batchCount: batchCount, livePreview: livePreview)
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: Paths.stateFile, options: .atomic) }
    }
}
