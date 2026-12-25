import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
final class TestChooser: SaveChoosing {
    var directory: URL?
    var respond: ((Result<SaveDestination?, Error>) -> Void)?
    var dismissed = false

    func choose(directory: URL?, name: String, completion: @escaping (Result<SaveDestination?, Error>) -> Void) {
        self.directory = directory
        respond = completion
    }
    func dismiss() { dismissed = true; respond = nil }
}

@MainActor
func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    try #require(condition())
}

@MainActor
final class ExportFixture {
    let suite = "test.export.\(UUID())"
    lazy var defaults = UserDefaults(suiteName: suite)!
    let chooser = TestChooser()
    let board = NSPasteboard.withUniqueName()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var url: URL { folder.appendingPathComponent("test.png") }
    let snapshot: ExportSnapshot
    lazy var output = ExportSession(defaults: defaults, chooser: chooser, pasteboard: { [unowned self] in board })

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let selection = Selection(displayID: SampleDesktop.primary, rect: CGRect(x: 4, y: 3, width: 60, height: 50))
        let black = Annotation(clip: selection.rect, content: .stroke(.mosaic, [
            CGPoint(x: 15, y: 17), CGPoint(x: 42, y: 29)
        ], ToolStyle(mosaic: .blackout), scale: 1))
        snapshot = ExportSnapshot(renderer: FrameRenderer(frozen: try SyntheticFrame.make()),
                                  selection: selection, history: [black], revision: 7)
        board.clearContents()
        board.setString("keep", forType: .string)
        output.validate = { $0 == 7 }
    }

    func cleanUp() {
        output.cancel()
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
struct ExportTests {
    @Test func nameAndReplacementRace() throws {
        #expect(SavePanel.filename(at: Date(timeIntervalSince1970: 0), zone: .gmt) == "截图 1970-01-01 00-00-00.png")
        let fixture = try ExportFixture()
        defer { fixture.cleanUp() }
        let url = fixture.url
        let old = Data("original".utf8)
        let new = Data("replacement".utf8)
        let absent = try SaveDestination(url)
        try old.write(to: url)
        #expect(throws: SaveFailure.changed) { try StagedPNG(new, for: absent).commit() }
        let confirmed = try SaveDestination(url)
        try old.write(to: url, options: .atomic)
        #expect(throws: SaveFailure.changed) { try StagedPNG(new, for: confirmed).commit() }
        #expect(try Data(contentsOf: url) == old)
        try StagedPNG(new, for: SaveDestination(url)).commit()
        #expect(try Data(contentsOf: url) == new)
    }

    @Test func declineThenSaveAndCopySamePixels() async throws {
        let fixture = try ExportFixture()
        defer { fixture.cleanUp() }
        let output = fixture.output
        let old = Data("original".utf8)
        try old.write(to: fixture.url)
        output.start(fixture.snapshot, save: true)
        #expect(fixture.chooser.directory == nil)
        let late = fixture.chooser.respond
        late?(.success(nil))
        #expect(output.phase == .idle)
        #expect(try Data(contentsOf: fixture.url) == old)
        output.start(fixture.snapshot, save: true)
        late?(.success(try SaveDestination(fixture.url)))
        #expect(output.phase == .choosing)
        try FileManager.default.removeItem(at: fixture.url)
        fixture.chooser.respond?(.success(try SaveDestination(fixture.url)))
        try await waitUntil { output.phase == .closed }
        #expect(fixture.board.string(forType: .string) == "keep")
        let file = try Data(contentsOf: fixture.url)
        let fresh = ExportSession(defaults: fixture.defaults, chooser: fixture.chooser, pasteboard: { fixture.board })
        fresh.validate = { _ in true }
        fresh.start(fixture.snapshot, save: true)
        #expect(fixture.chooser.directory?.standardizedFileURL == fixture.folder.standardizedFileURL)
        fixture.chooser.respond?(.success(nil))
        fresh.start(fixture.snapshot, save: false)
        try await waitUntil { fresh.phase == .closed }
        let items = try #require(fixture.board.pasteboardItems)
        #expect(items.count == 1)
        #expect(items.first?.types == [.png])
        let data = try #require(items.first?.data(forType: .png))
        #expect(file == data)
        let image = try SyntheticFrame.decode(data)
        #expect(image.width == 60 && image.height == 50)
        #expect(try SyntheticFrame.sample(image, 11, 14) == "#000000")
    }

    @Test func failuresLeaveStateAndOldContentAvailable() async throws {
        let fixture = try ExportFixture()
        defer { fixture.cleanUp() }
        let missing = fixture.folder.appendingPathComponent("missing/target.png")
        let failedOutputs = [
            ExportSession(defaults: fixture.defaults, chooser: fixture.chooser, pasteboard: { fixture.board },
                          encode: { _ in throw RenderFailure.encoding }),
            ExportSession(defaults: fixture.defaults, chooser: fixture.chooser, pasteboard: { fixture.board },
                          copy: { _, _ in false }),
            fixture.output
        ]
        for output in failedOutputs {
            output.validate = { _ in true }
            var message: String?
            output.onResult = { if case .returned(let reason) = $0 { message = reason } }
            output.start(fixture.snapshot, save: output === fixture.output)
            if output === fixture.output { fixture.chooser.respond?(.success(try SaveDestination(missing))) }
            try await waitUntil { output.phase == .idle }
            #expect(message != nil)
            #expect(fixture.board.string(forType: .string) == "keep")
            #expect(!FileManager.default.fileExists(atPath: missing.path))
        }
    }

    @Test func invalidatedBeforeCommitAndLatePanelCannotPublish() async throws {
        let fixture = try ExportFixture()
        defer { fixture.cleanUp() }
        var checks = 0
        fixture.output.validate = { _ in checks += 1; return checks < 3 }
        fixture.output.start(fixture.snapshot, save: false)
        try await waitUntil { fixture.output.phase == .closed }
        #expect(checks == 3)
        #expect(fixture.board.string(forType: .string) == "keep")
        let next = ExportSession(defaults: fixture.defaults, chooser: fixture.chooser, pasteboard: { fixture.board })
        next.validate = { _ in true }
        next.start(fixture.snapshot, save: true)
        let late = fixture.chooser.respond
        next.cancel()
        late?(.success(try SaveDestination(fixture.url)))
        #expect(next.phase == .closed)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
        #expect(fixture.chooser.dismissed)
    }
}
