import AppKit
import UniformTypeIdentifiers

@MainActor
protocol SaveChoosing: AnyObject {
    func choose(directory: URL?, name: String, completion: @escaping (Result<SaveDestination?, Error>) -> Void)
    func dismiss()
}

@MainActor
final class SavePanel: NSObject, SaveChoosing, NSOpenSavePanelDelegate {
    private var panel: NSSavePanel?
    private var accepted: SaveDestination?

    static func filename(at date: Date, zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return "截图 \(formatter.string(from: date)).png"
    }

    func choose(directory: URL?, name: String, completion: @escaping (Result<SaveDestination?, Error>) -> Void) {
        let panel = NSSavePanel()
        self.panel = panel
        accepted = nil
        panel.delegate = self
        panel.allowedContentTypes = [.png]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = name
        panel.directoryURL = directory ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.panel === panel else { return }
            self.panel = nil
            defer { accepted = nil }
            guard response == .OK, let url = panel.url else { completion(.success(nil)); return }
            do {
                let destination = try SaveDestination(url)
                if let accepted, accepted != destination { throw SaveFailure.changed }
                // Use the URL returned by the panel, which carries the sandbox grant.
                completion(.success(destination))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        accepted = try SaveDestination(url)
    }

    func dismiss() {
        let previous = panel
        panel = nil
        accepted = nil
        previous?.cancel(nil)
        previous?.orderOut(nil)
    }
}
