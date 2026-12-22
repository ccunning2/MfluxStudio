import AppKit
import Foundation
import ImageIO

enum Paths {
    static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Mflux Studio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var capabilitiesCache: URL { appSupport.appendingPathComponent("capabilities.json") }
    static var historyFile: URL { appSupport.appendingPathComponent("history.json") }
    static var stateFile: URL { appSupport.appendingPathComponent("state.json") }

    static var defaultOutputDir: String {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mflux Studio").path
    }

    /// Finds the directory containing the mflux executables. GUI apps don't inherit the shell PATH,
    /// so check common locations first, then ask a login shell.
    static func detectBinDir() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                          "\(home)/.local/share/uv/tools/mflux/bin"]
        for dir in candidates where FileManager.default.isExecutableFile(atPath: "\(dir)/mflux-generate") {
            return dir
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v mflux-generate"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty else { return nil }
        return URL(fileURLWithPath: out).deletingLastPathComponent().path
    }
}

enum Shell {
    static func quote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isLetter || $0.isNumber || "-_./=:,+@%".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func commandLine(_ exe: String, _ args: [String]) -> String {
        ([exe] + args).map(quote).joined(separator: " ")
    }
}

/// Downsampled thumbnails, cached in memory.
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    func thumbnail(for url: URL, maxPixel: Int = 384) -> NSImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let img = cache.object(forKey: key) { return img }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key)
        return img
    }

    func invalidate(_ url: URL) {
        for size in [96, 256, 384] { cache.removeObject(forKey: "\(url.path)#\(size)" as NSString) }
    }
}

func imagePixelSize(_ url: URL) -> CGSize? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int,
          let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return CGSize(width: w, height: h)
}

extension Duration {
    var short: String {
        let s = Int(components.seconds)
        return s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"
    }
}
