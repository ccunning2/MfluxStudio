import SwiftUI

struct ControlsView: View {
    @Environment(AppState.self) private var state
    @State private var showAdvanced = false

    var body: some View {
        if let spec = state.spec {
            Form {
                commandSection(spec)
                promptSection(spec)
                inputsSection(spec)
                imageSection(spec)
                loraSection(spec)
                advancedSection(spec)
            }
            .formStyle(.grouped)
            .safeAreaInset(edge: .bottom) { generateBar }
        } else {
            CapabilitiesStatusView()
        }
    }

    // MARK: Sections

    @ViewBuilder private func commandSection(_ spec: CommandSpec) -> some View {
        @Bindable var state = state
        Section {
            Picker("Pipeline", selection: Binding(get: { state.selectedCommand }, set: { state.selectCommand($0) })) {
                ForEach(CommandSpec.Group.allCases, id: \.self) { group in
                    Section(group.rawValue) {
                        ForEach(state.commands.filter { $0.group == group }) { c in
                            Text(c.shortName).tag(c.command)
                        }
                    }
                }
            }
            if let d = spec.description {
                Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if spec.option("--model") != nil { ModelField(spec: spec) }
            if let q = spec.option("--quantize") { OptionRow(option: q, value: state.binding("--quantize")) }
        }
    }

    @ViewBuilder private func promptSection(_ spec: CommandSpec) -> some View {
        @Bindable var state = state
        if spec.option("--prompt") != nil {
            Section("Prompt") {
                PromptEditor(text: $state.prompt, placeholder: "Describe the image…", minHeight: 90)
                if let neg = spec.option("--negative-prompt") {
                    VStack(alignment: .leading, spacing: 2) {
                        PromptEditor(text: $state.negativePrompt, placeholder: "Negative prompt", minHeight: 40)
                        if neg.status == "conditional", let c = neg.condition {
                            Text("Only when \(c)").font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func inputsSection(_ spec: CommandSpec) -> some View {
        @Bindable var state = state
        let images = spec.imageOptions
        if !images.isEmpty || spec.option("--image") != nil {
            Section("Inputs") {
                ForEach(images) { o in
                    OptionRow(option: o, value: state.binding(o.flag))
                }
                if spec.option("--image") != nil {
                    ImageWell(title: "Init image (img2img)", path: $state.initImagePath,
                              help: spec.option("--image")?.help, height: images.isEmpty ? 120 : 90)
                    if !state.initImagePath.isEmpty {
                        LabeledContent("Strength") {
                            HStack {
                                Slider(value: $state.initImageStrength, in: 0...1)
                                Text(state.initImageStrength, format: .number.precision(.fractionLength(2)))
                                    .monospacedDigit().frame(width: 34)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func imageSection(_ spec: CommandSpec) -> some View {
        @Bindable var state = state
        Section("Image") {
            if spec.option("--width") != nil && spec.option("--height") != nil { SizeRow(spec: spec) }
            if let o = spec.option("--steps") {
                OptionRow(option: o, value: state.binding("--steps"))
            }
            if let o = spec.option("--guidance") {
                OptionRow(option: o, value: state.binding("--guidance"))
            }
            if spec.option("--seed") != nil {
                Toggle("Random seed", isOn: $state.randomSeed)
                if !state.randomSeed {
                    LabeledContent("Seed") {
                        HStack {
                            TextField("", text: $state.seedText, prompt: Text("e.g. 42 or 1 2 3"))
                            Button { state.seedText = String(Int.random(in: 0..<1_000_000_000)) } label: {
                                Image(systemName: "dice")
                            }
                            .buttonStyle(.borderless).help("Random seed")
                        }
                    }
                }
                Stepper(value: $state.batchCount, in: 1...64) {
                    LabeledContent("Images", value: "\(state.batchCount)")
                }
            }
            if spec.option("--stepwise-image-output-dir") != nil {
                Toggle("Live step previews", isOn: $state.livePreview)
                    .help("Decode an image after each step so you can watch it form. Slows generation down.")
            }
        }
    }

    @ViewBuilder private func loraSection(_ spec: CommandSpec) -> some View {
        @Bindable var state = state
        if spec.option("--lora") != nil {
            Section {
                ForEach($state.loras) { $lora in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("", text: $lora.path, prompt: Text("file, org/repo or repo:file.safetensors"))
                                .labelsHidden()
                            Button { if let u = chooseFile(images: false).first { lora.path = u.path } } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.borderless)
                            Button { state.loras.removeAll { $0.id == lora.id } } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                        HStack {
                            Slider(value: $lora.scale, in: 0...2)
                            Text(lora.scale, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 34)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("LoRAs")
                    Spacer()
                    Button { state.loras.append(LoraEntry(path: "")) } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private func advancedSection(_ spec: CommandSpec) -> some View {
        let opts = spec.advancedOptions
        if !opts.isEmpty {
            Section {
                DisclosureGroup("Advanced (\(opts.count))", isExpanded: $showAdvanced) {
                    ForEach(opts) { o in
                        OptionRow(option: o, value: state.binding(o.flag))
                    }
                }
            }
        }
    }

    private var generateBar: some View {
        VStack(spacing: 6) {
            let issues = state.validationIssues
            if let first = issues.first {
                Text(first).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                state.generate()
            } label: {
                HStack {
                    Image(systemName: "sparkles")
                    Text(state.currentJob == nil ? "Generate" : "Add to Queue")
                    if state.queuedCount > 0 { Text("(\(state.queuedCount) queued)").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(!issues.isEmpty)
            .help("⌘↩")
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Pieces

struct PromptEditor: View {
    @Binding var text: String
    let placeholder: String
    let minHeight: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: minHeight)
            if text.isEmpty {
                Text(placeholder).foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        .labelsHidden()
    }
}

struct ModelField: View {
    @Environment(AppState.self) private var state
    let spec: CommandSpec

    /// Built-in models grouped by the pipeline that runs them (excluding this one).
    private var otherPipelines: [(CommandSpec, [String])] {
        var groups: [String: (CommandSpec, [String])] = [:]
        for m in state.builtinModels where state.command(spec, accepts: m) != true {
            guard let p = state.pipeline(for: m) else { continue }
            groups[p.command, default: (p, [])].1.append(m)
        }
        return groups.values.sorted { $0.0.shortName.localizedStandardCompare($1.0.shortName) == .orderedAscending }
    }

    var body: some View {
        let binding = state.binding("--model")
        let compatible = state.builtinModels.filter { state.command(spec, accepts: $0) == true }
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Model") {
                HStack(spacing: 4) {
                    TextField("", text: binding, prompt: Text(spec.traits?.defaultModel ?? "default"))
                    Menu {
                        Button("Default") { binding.wrappedValue = "" }
                        if !compatible.isEmpty {
                            Section("\(spec.shortName) models") {
                                ForEach(compatible, id: \.self) { m in Button(m) { binding.wrappedValue = m } }
                            }
                        }
                        Menu("Other pipelines") {
                            ForEach(otherPipelines, id: \.0.command) { p, models in
                                Menu(p.shortName) {
                                    ForEach(models, id: \.self) { m in
                                        Button(m) { state.switchPipeline(toRunModel: m) }
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Local folder…") { if let u = chooseFolder() { binding.wrappedValue = u.path } }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            if let mm = state.modelMismatch {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(mm.model) is not a \(spec.shortName) model.")
                        .font(.caption).foregroundStyle(.orange)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if let t = mm.target {
                        Button("Switch to \(t.shortName)") { state.switchPipeline(toRunModel: mm.model) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .help(spec.option("--model")?.help ?? "")
    }
}

struct SizeRow: View {
    @Environment(AppState.self) private var state
    let spec: CommandSpec

    private static let presets: [(String, Int, Int)] = [
        ("Square 1024", 1024, 1024), ("Square 768", 768, 768), ("Square 512", 512, 512),
        ("Portrait 3:4", 896, 1152), ("Portrait 2:3", 832, 1248), ("Portrait 9:16", 768, 1344),
        ("Landscape 4:3", 1152, 896), ("Landscape 3:2", 1248, 832), ("Landscape 16:9", 1344, 768),
    ]

    var body: some View {
        let w = state.binding("--width"), h = state.binding("--height")
        let ph = spec.sizeDefaultsToSource ? "source" : "auto"
        LabeledContent("Size") {
            HStack(spacing: 4) {
                TextField("", text: w, prompt: Text(ph)).frame(width: 60).multilineTextAlignment(.trailing)
                Button { let t = w.wrappedValue; w.wrappedValue = h.wrappedValue; h.wrappedValue = t } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderless).help("Swap width and height")
                TextField("", text: h, prompt: Text(ph)).frame(width: 60)
                Menu {
                    ForEach(Self.presets, id: \.0) { p in
                        Button("\(p.0)  —  \(p.1)×\(p.2)") { w.wrappedValue = String(p.1); h.wrappedValue = String(p.2) }
                    }
                    Divider()
                    Button("Source / auto") { w.wrappedValue = ""; h.wrappedValue = "" }
                } label: { Image(systemName: "aspectratio") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .help("Pixels, or a scale such as 2x when the pipeline takes a source image.")
    }
}

struct CapabilitiesStatusView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        switch state.capabilitiesStatus {
        case .failed(let msg):
            ContentUnavailableView {
                Label("mflux not available", systemImage: "exclamationmark.triangle")
            } description: { Text(msg) } actions: {
                Button("Open Settings") { openSettings() }
                Button("Retry") { state.loadCapabilities(refresh: true) }
            }
        default:
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading mflux capabilities…").foregroundStyle(.secondary)
                Text("(first launch only — takes a few seconds)").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
