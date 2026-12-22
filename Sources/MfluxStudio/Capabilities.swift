import Foundation

// MARK: - Loose JSON value (parser defaults, choices, etc. can be any JSON type)

enum JSONValue: Codable, Hashable {
    case null, bool(Bool), int(Int), double(Double), string(String)
    case array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var display: String? {
        switch self {
        case .null: return nil
        case .bool(let v): return v ? "on" : "off"
        case .int(let v): return String(v)
        case .double(let v): return String(v)
        case .string(let v): return v
        case .array(let v): return v.compactMap(\.display).joined(separator: " ")
        case .object: return nil
        }
    }

    var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
}

// MARK: - Schema emitted by `mflux-capabilities --format json`

struct CapabilitiesFile: Codable {
    var schemaVersion: JSONValue?
    var mfluxVersion: String?
    var commands: [CommandSpec]
}

struct Traits: Codable, Hashable {
    var lora: Bool?
    var img2img: Bool?
    var controlnet: Bool?
    var outpaint: Bool?
    var metadataConfig: Bool?
    var defaultModel: String?
    var supportsGuidance: Bool?
}

struct CommandSpec: Codable, Hashable, Identifiable {
    var command: String
    var description: String?
    var traits: Traits?
    var options: [OptionSpec]
    var id: String { command }
}

struct OptionSpec: Codable, Hashable, Identifiable {
    var flag: String
    var type: String
    var parserDefault: JSONValue?
    var status: String
    var aliases: [String]?
    var nargs: JSONValue?
    var reason: String?
    var choices: [JSONValue]?
    var choiceGroup: Int?
    var choiceRequired: Bool?
    var condition: String?
    var required: Bool?
    var help: String?

    var id: String { flag }
}

// MARK: - Interpretation helpers

enum OptionKind: Equatable {
    case toggle            // store_true style
    case triState(String)  // --x / --no-x ; payload is the negative flag
    case choice([String])
    case image(multi: Bool)
    case file
    case number(isInt: Bool, multi: Bool)
    case text(multi: Bool)
}

extension OptionSpec {
    /// Flags the app manages itself; never shown as generic controls.
    static let managedFlags: Set<String> = [
        "--prompt", "--negative-prompt", "--prompt-file", "--output", "--seed", "--auto-seeds",
        "--stepwise-image-output-dir", "--verbose", "--config-from-conf",
        "--lora", "--lora-paths", "--lora-scales", "--image",
        "--model", "--quantize", "--width", "--height", "--steps", "--guidance",
    ]

    var isUsable: Bool {
        guard status == "honored" || status == "conditional" else { return false }
        if (help ?? "").hasPrefix("[DEPRECATED") { return false }
        return true
    }

    var isMulti: Bool {
        if case .string(let s) = nargs { return s == "+" || s == "*" }
        if case .int(let n) = nargs { return n > 1 }
        return false
    }

    var negativeAlias: String? {
        aliases?.first { $0 == "--no-" + flag.dropFirst(2) }
    }

    var defaultBool: Bool { parserDefault?.boolValue ?? false }

    var placeholder: String {
        if let d = parserDefault?.display, !d.isEmpty { return d }
        return isMulti ? "space separated" : "default"
    }

    var label: String {
        flag.dropFirst(2).split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    var kind: OptionKind {
        if type == "bool" {
            if let neg = negativeAlias { return .triState(neg) }
            return .toggle
        }
        if let choices, !choices.isEmpty { return .choice(choices.compactMap(\.display)) }
        let lower = flag.lowercased()
        let imageish = lower.contains("image") || lower.contains("mask") || lower == "--control"
        if (type == "path" || type == "str") && imageish { return .image(multi: isMulti) }
        if type == "path" { return .file }
        if type == "int" { return .number(isInt: true, multi: isMulti) }
        if type == "float" { return .number(isInt: false, multi: isMulti) }
        return .text(multi: isMulti)
    }
}

extension CommandSpec {
    func option(_ flag: String) -> OptionSpec? {
        options.first { $0.flag == flag && $0.isUsable }
    }

    var shortName: String {
        var n = command
        for p in ["mflux-generate-", "mflux-"] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)); break }
        if command == "mflux-generate" { return "FLUX.1" }
        return n.split(separator: "-").map { part -> String in
            let s = String(part)
            let special = ["z": "Z", "qwen": "Qwen", "flux2": "FLUX.2", "flux3": "FLUX.3", "fibo": "FIBO", "fibo2": "FIBO 2",
                           "ernie": "ERNIE", "seedvr2": "SeedVR2", "controlnet": "ControlNet", "krea2": "Krea 2",
                           "catvton": "CatVTON", "ideogram4": "Ideogram 4", "ideogram4.6": "Ideogram 4.6"]
            return special[s] ?? (s.prefix(1).uppercased() + s.dropFirst())
        }.joined(separator: " ")
    }

    enum Group: String, CaseIterable { case textToImage = "Text to Image", edit = "Edit & Inpaint", guided = "Guided & ControlNet", upscale = "Upscale" }

    var group: Group {
        let c = command
        if c.contains("upscale") { return .upscale }
        if c.contains("controlnet") || c.contains("depth") || c.contains("concept") { return .guided }
        if c.contains("edit") || c.contains("kontext") || c.contains("in-context") || c.contains("fill") || c.contains("redux") { return .edit }
        return .textToImage
    }

    /// Commands where width/height should default to the source image.
    var sizeDefaultsToSource: Bool {
        group != .textToImage
    }

    /// Built-in model names, parsed from the --model help text.
    var modelSuggestions: [String] {
        guard let help = options.first(where: { $0.flag == "--model" })?.help,
              let start = help.range(of: "built-in model name ("),
              let end = help.range(of: ")", range: start.upperBound..<help.endIndex) else { return [] }
        return help[start.upperBound..<end.lowerBound]
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Options shown under "Inputs" (images, masks).
    var imageOptions: [OptionSpec] {
        options.filter { $0.isUsable && !OptionSpec.managedFlags.contains($0.flag) && { if case .image = $0.kind { return true }; return false }($0) }
    }

    /// Everything else, shown under "Advanced".
    var advancedOptions: [OptionSpec] {
        options.filter { o in
            guard o.isUsable, !OptionSpec.managedFlags.contains(o.flag) else { return false }
            if case .image = o.kind { return false }
            return true
        }
    }

    var promptRequired: Bool {
        guard let p = options.first(where: { $0.flag == "--prompt" }) else { return false }
        return p.required == true || p.choiceRequired == true
    }
}

// MARK: - Which built-in models run in which pipeline
//
// mflux doesn't publish this, so it's derived from names: a model belongs to the pipeline whose
// name (minus "image" and variant words like -edit/-controlnet) is the longest prefix of the
// model's name. A pipeline also accepts letter-suffixed variants of its family (z-image ⇢
// z-image-turbo) but not a new version number (qwen ⇢ qwen-image-2.1, fibo ⇢ fibo2).
enum ModelFamily {
    static let flux1Commands: Set<String> = [
        "mflux-generate", "mflux-concept", "mflux-concept-from-image", "mflux-generate-controlnet",
        "mflux-generate-depth", "mflux-generate-fill", "mflux-generate-in-context",
        "mflux-generate-in-context-catvton", "mflux-generate-in-context-edit", "mflux-generate-kontext",
        "mflux-generate-redux", "mflux-upscale-controlnet",
    ]
    private static let variantWords = ["-edit", "-controlnet", "-in-context", "-catvton", "-concept",
                                       "-from-image", "-depth", "-fill", "-redux", "-kontext"]
    static let flux1 = "FLUX1"

    static func norm(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "image", with: "").filter { $0.isLetter || $0.isNumber }
    }

    static func core(ofCommand command: String) -> String {
        if flux1Commands.contains(command) { return flux1 }
        var s = command
        for p in ["mflux-generate-", "mflux-upscale-", "mflux-"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)); break }
        for w in variantWords { s = s.replacingOccurrences(of: w, with: "") }
        return norm(s)
    }

    /// The family core a built-in model name belongs to, or nil if it matches none.
    static func family(ofModel model: String, cores: Set<String>) -> String? {
        let m = model.lowercased()
        if m == "dev" || m == "schnell" || m.hasPrefix("dev-") || m.hasPrefix("schnell-") || m.hasPrefix("krea-dev") {
            return flux1
        }
        let nm = norm(m)
        return cores.filter { $0 != flux1 && !$0.isEmpty && nm.hasPrefix($0) }.max { $0.count < $1.count }
    }

    static func accepts(commandCore core: String, modelFamily fam: String) -> Bool {
        if core == fam { return true }
        guard core != flux1, fam != flux1, fam.hasPrefix(core), let next = fam.dropFirst(core.count).first else { return false }
        return next.isLetter
    }
}
