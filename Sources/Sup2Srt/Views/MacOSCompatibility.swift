import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - macOS 11.5+ SwiftUI Compatibility Extensions

public extension View {
    @ViewBuilder
    func compatProminentButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else if #available(macOS 12.0, *) {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(CompatProminentButtonStyle())
        }
        #else
        if #available(macOS 12.0, *) {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(CompatProminentButtonStyle())
        }
        #endif
    }

    @ViewBuilder
    func compatBorderedButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else if #available(macOS 12.0, *) {
            self.buttonStyle(.bordered)
        } else {
            self.buttonStyle(BorderedButtonStyle())
        }
        #else
        if #available(macOS 12.0, *) {
            self.buttonStyle(.bordered)
        } else {
            self.buttonStyle(BorderedButtonStyle())
        }
        #endif
    }

    @ViewBuilder
    func compatLinkButton() -> some View {
        if #available(macOS 12.0, *) {
            self.buttonStyle(.link)
        } else {
            self.buttonStyle(LinkButtonStyle())
        }
    }

    @ViewBuilder
    func compatMonospacedDigit() -> some View {
        if #available(macOS 12.0, *) {
            self.monospacedDigit()
        } else {
            self
        }
    }
}

private struct CompatProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isEnabled
                            ? (configuration.isPressed ? Color.accentColor.opacity(0.8) : Color.accentColor)
                            : Color.secondary.opacity(0.35)
                    )
            )
    }
}

// MARK: - Drag & Drop URL Helper

public enum DropURLHelper {
    @discardableResult
    public static func loadFileURLs(
        from providers: [NSItemProvider],
        completion: @escaping ([URL]) -> Void
    ) -> Bool {
        let typeIdentifier = UTType.fileURL.identifier
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(typeIdentifier) }
        guard !fileProviders.isEmpty else { return false }

        let lock = NSLock()
        var urls: [URL] = []
        let group = DispatchGroup()

        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                defer { group.leave() }
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else if let nsURL = item as? NSURL {
                    resolvedURL = nsURL as URL
                } else {
                    resolvedURL = nil
                }

                if let url = resolvedURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            if !urls.isEmpty {
                completion(urls)
            }
        }
        return true
    }
}

// MARK: - Decoded PGS Image Cache

public final class PGSImageCache: @unchecked Sendable {
    public static let shared = PGSImageCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 256
    }

    public func image(for itemId: UUID, pngData: Data) -> NSImage? {
        let key = "\(itemId.uuidString)_\(pngData.count)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let decoded = NSImage(data: pngData) else {
            return nil
        }
        cache.setObject(decoded, forKey: key)
        return decoded
    }
}
