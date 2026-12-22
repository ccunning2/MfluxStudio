import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Thumbnail: View {
    let url: URL
    var maxPixel = 256
    var contentMode: ContentMode = .fill
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .task(id: url) {
            let url = url, px = maxPixel
            image = await Task.detached(priority: .userInitiated) { ThumbnailCache.shared.thumbnail(for: url, maxPixel: px) }.value
        }
    }
}

func chooseFile(images: Bool, multiple: Bool = false) -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = multiple
    if images { panel.allowedContentTypes = [.image] }
    return panel.runModal() == .OK ? panel.urls : []
}

func chooseFolder(start: String? = nil) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    if let start { panel.directoryURL = URL(fileURLWithPath: (start as NSString).expandingTildeInPath) }
    return panel.runModal() == .OK ? panel.url : nil
}

/// Drop target / picker for a single image path.
struct ImageWell: View {
    let title: String
    @Binding var path: String
    var help: String?
    var height: CGFloat = 120
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                if !path.isEmpty {
                    Button { path = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Clear")
                }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: path.isEmpty ? [5] : []))
                    .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
                    .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Color.accentColor.opacity(0.1) : .clear))
                if path.isEmpty {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.badge.plus").font(.title2)
                        Text("Drop an image or click").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                } else {
                    Thumbnail(url: URL(fileURLWithPath: path), contentMode: .fit).padding(4)
                }
            }
            .frame(height: height)
            .contentShape(Rectangle())
            .onTapGesture { if let u = chooseFile(images: true).first { path = u.path } }
            .dropDestination(for: URL.self) { urls, _ in
                guard let u = urls.first(where: \.isFileURL) else { return false }
                path = u.path
                return true
            } isTargeted: { targeted = $0 }
            if !path.isEmpty {
                Text((path as NSString).lastPathComponent)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .help(help ?? "")
    }
}

/// Drop target for a list of images (stored newline-separated).
struct MultiImageWell: View {
    let title: String
    @Binding var joined: String
    var help: String?
    @State private var targeted = false

    private var paths: [String] { joined.split(separator: "\n").map(String.init) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(paths.count)").foregroundStyle(.secondary).font(.caption)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(paths.enumerated()), id: \.offset) { idx, p in
                        Thumbnail(url: URL(fileURLWithPath: p), maxPixel: 160)
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .topTrailing) {
                                Button { remove(idx) } label: {
                                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .buttonStyle(.borderless).padding(2)
                            }
                            .help(p)
                    }
                    Button {
                        add(chooseFile(images: true, multiple: true))
                    } label: {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                            .foregroundStyle(targeted ? Color.accentColor : .secondary)
                            .frame(width: 72, height: 72)
                            .overlay(Image(systemName: "plus").foregroundStyle(.secondary))
                    }
                    .buttonStyle(.plain)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                add(urls.filter(\.isFileURL))
                return true
            } isTargeted: { targeted = $0 }
        }
        .help(help ?? "")
    }

    private func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        joined = (paths + urls.map(\.path)).joined(separator: "\n")
    }

    private func remove(_ idx: Int) {
        var p = paths
        p.remove(at: idx)
        joined = p.joined(separator: "\n")
    }
}

/// A generic control for any mflux option, chosen from its type in the capabilities schema.
struct OptionRow: View {
    let option: OptionSpec
    @Binding var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            control
            if option.status == "conditional", let c = option.condition {
                Text("Only when \(c)").font(.caption2).foregroundStyle(.orange)
            }
        }
        .help(option.help ?? "")
    }

    @ViewBuilder private var control: some View {
        switch option.kind {
        case .toggle:
            Toggle(option.label, isOn: Binding(
                get: { value.isEmpty ? option.defaultBool : value == "true" },
                set: { value = $0 == option.defaultBool ? "" : ($0 ? "true" : "false") }))
        case .triState:
            Picker(option.label, selection: $value) {
                Text("Default (\(option.defaultBool ? "on" : "off"))").tag("")
                Text("On").tag("on")
                Text("Off").tag("off")
            }
        case .choice(let choices):
            Picker(option.label, selection: $value) {
                Text("Default\(option.parserDefault?.display.map { " (\($0))" } ?? "")").tag("")
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
        case .image(let multi):
            if multi { MultiImageWell(title: option.label, joined: $value, help: option.help) }
            else { ImageWell(title: option.label, path: $value, help: option.help) }
        case .file:
            LabeledContent(option.label) {
                HStack {
                    TextField("", text: $value, prompt: Text("none"))
                    Button("Choose…") { if let u = chooseFile(images: false).first { value = u.path } }
                }
            }
        case .number, .text:
            TextField(option.label, text: $value, prompt: Text(option.placeholder))
        }
    }
}
