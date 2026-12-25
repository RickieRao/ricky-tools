import AppKit

struct ExportSnapshot: Sendable {
    let renderer: FrameRenderer
    let selection: Selection
    let history: [Annotation]
    let revision: UInt64
}

@MainActor
final class ExportSession {
    enum Phase: Equatable { case idle, choosing, preparing, writing, closed }
    enum Result { case copied, saved, displayChanged, returned(String?) }

    private(set) var phase = Phase.idle
    private var requestID = UUID()
    private var task: Task<Void, Never>?
    private let defaults: UserDefaults
    private let chooser: SaveChoosing
    private let pasteboard: () -> NSPasteboard
    private let encode: @Sendable (FlattenedImage) async throws -> Data
    private let write: @Sendable (StagedPNG) async throws -> Void
    private let copy: @MainActor (NSPasteboard, Data) -> Bool
    private static let directoryKey = "lastScreenshotDirectory"
    var validate: (UInt64) -> Bool = { _ in false }
    var onResult: (Result) -> Void = { _ in }

    init(defaults: UserDefaults = .standard, chooser: SaveChoosing = SavePanel(),
         pasteboard: @escaping () -> NSPasteboard = { .general },
         encode: @escaping @Sendable (FlattenedImage) async throws -> Data = { try PNGEncoder.encode($0) },
         write: @escaping @Sendable (StagedPNG) async throws -> Void = { try $0.commit() },
         copy: @escaping @MainActor (NSPasteboard, Data) -> Bool = ExportSession.copyPNG) {
        self.defaults = defaults
        self.chooser = chooser
        self.pasteboard = pasteboard
        self.encode = encode
        self.write = write
        self.copy = copy
    }

    static func copyPNG(to pasteboard: NSPasteboard, data: Data) -> Bool {
        let end = CaptureTiming.begin("Write clipboard")
        defer { end() }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    func start(_ snapshot: ExportSnapshot, save: Bool) {
        guard phase == .idle else { return }
        let id = UUID()
        requestID = id
        if save {
            phase = .choosing
            chooser.choose(directory: defaults.url(forKey: Self.directoryKey), name: SavePanel.filename(at: Date())) {
                [weak self] result in
                guard let self, requestID == id, phase == .choosing else { return }
                switch result {
                case .success(nil): finish(.returned(nil))
                case .success(let destination?): prepare(snapshot, id: id, destination: destination)
                case .failure(let error): finish(.returned(Self.fileMessage(error)))
                }
            }
        } else {
            prepare(snapshot, id: id, destination: nil)
        }
    }

    private func valid(_ id: UUID, revision: UInt64) -> Bool {
        guard id == requestID, phase == .preparing else { return false }
        guard validate(revision) else { finish(.displayChanged); return false }
        return true
    }

    private func prepare(_ snapshot: ExportSnapshot, id: UUID, destination: SaveDestination?) {
        phase = .preparing
        task = Task { [weak self] in
            guard let self, valid(id, revision: snapshot.revision) else { return }
            let scoped = destination?.url.startAccessingSecurityScopedResource() == true
            defer { if scoped { destination?.url.stopAccessingSecurityScopedResource() } }
            do {
                let image = try await snapshot.renderer.flatten(history: snapshot.history, crop: snapshot.selection.rect)
                guard valid(id, revision: snapshot.revision) else { return }
                let data = try await encode(image)
                guard valid(id, revision: snapshot.revision) else { return }
                if let destination {
                    let file = try await Self.stage(data, for: destination)
                    guard valid(id, revision: snapshot.revision) else { return }
                    phase = .writing
                    try await write(file)
                    defaults.set(destination.url.deletingLastPathComponent(), forKey: Self.directoryKey)
                    finish(.saved)
                } else {
                    phase = .writing
                    finish(copy(pasteboard(), data) ? .copied : .returned("复制失败，剪贴板可能已清空。请重试或保存图片"))
                }
            } catch {
                guard id == requestID, phase != .closed else { return }
                let message = error is RenderFailure || destination == nil
                    ? "无法生成图片，请重试、撤销或缩小选区" : Self.fileMessage(error)
                finish(.returned(message))
            }
        }
    }

    private nonisolated static func stage(_ data: Data, for destination: SaveDestination) async throws -> StagedPNG {
        try Task.checkCancellation()
        return try StagedPNG(data, for: destination)
    }

    private static func fileMessage(_ error: Error) -> String {
        switch error {
        case SaveFailure.changed: return "目标文件已变化，请重新选择并确认替换"
        case SaveFailure.unsupported: return "请选择普通 PNG 文件，或改用复制"
        default: return "保存失败，\(error.localizedDescription) 请更换位置或复制图片"
        }
    }

    private func finish(_ result: Result) {
        task = nil
        requestID = UUID()
        if case .returned = result { phase = .idle } else { phase = .closed }
        onResult(result)
    }

    func cancel() {
        guard phase != .writing else { return }
        requestID = UUID()
        phase = .closed
        task?.cancel()
        task = nil
        chooser.dismiss()
    }
}
