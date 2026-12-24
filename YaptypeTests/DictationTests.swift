import XCTest
import CoreGraphics
@testable import Yaptype

final class DictationTests: XCTestCase {
    @MainActor
    func testOppositeOptionDoesNotBlockRelease() async throws {
        let service = HotkeyService()
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: true))
        event.setIntegerValueField(.keyboardEventKeycode, value: 61)
        var sequence: [Bool] = []
        service.onPress = { _ in sequence.append(true) }
        service.onRelease = { _ in sequence.append(false) }
        for bits: UInt64 in [0x40, 0x40, 0x20] {
            event.flags = [.maskAlternate, CGEventFlags(rawValue: bits)]
            _ = service.handle(event: event, type: .flagsChanged)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(sequence, [true, false])
    }

    @MainActor
    func testReleaseUsesEventTime() {
        let pipeline = DictationPipeline()
        pipeline.phase = .transcribing
        pipeline.handleHotkeyPress(at: 10)
        pipeline.phase = .recording
        pipeline.handleHotkeyRelease(at: 10.1)
        XCTAssertEqual(pipeline.phase, .recording)
        pipeline.phase = .transcribing
        pipeline.handleHotkeyPress(at: 11)
        pipeline.phase = .recording
        pipeline.handleHotkeyRelease(at: 11.5)
        XCTAssertNotEqual(pipeline.phase, .recording)
        pipeline.cancel()
    }

    @MainActor
    func testCancelBeforeFinishTaskStarts() async throws {
        let pipeline = DictationPipeline()
        pipeline.phase = .recording
        pipeline.finishRecording()
        XCTAssertNotEqual(pipeline.phase, .recording)
        pipeline.cancel()
        pipeline.phase = .recording
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(pipeline.phase, .recording)
        pipeline.cancel()
    }

    @MainActor
    func testLocalSpeechFixture() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/audit/speech.aiff")
        guard FileManager.default.fileExists(atPath: fixture.path),
              ModelManager.shared.installedIDs.contains(WhisperModelSpec.recommendedID) else {
            throw XCTSkip("Requires local Large v3 Turbo and synthetic speech fixture")
        }
        let input = try await AudioFileDecoder.decode(fixture)
        let result = try await TranscriptionService.shared.transcribe(
            samples: input.samples, modelID: WhisperModelSpec.recommendedID, language: .auto
        )
        XCTAssertTrue(result.lowercased().contains("bicycle"), result)
    }
}

extension DictationTests {
    @MainActor
    func testPrivateRestoreIsOptInAndPreservesExistingModels() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let store = base.appendingPathComponent("Local Speech Assets")
        for name in ["MLX", "Models"] {
            try fm.createDirectory(at: store.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data([42]).write(to: store.appendingPathComponent(name + "/payload"))
        }
        try ModelManager.restorePersonalModels(support: base)
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("Yaptype").path))
        try Data().write(to: store.appendingPathComponent(".restore-yaptype"))
        try ModelManager.restorePersonalModels(support: base)
        for name in ["MLX", "Models"] {
            let copy = base.appendingPathComponent("Yaptype/" + name + "/payload")
            XCTAssertEqual(try Data(contentsOf: copy), Data([42]))
            try Data([1]).write(to: copy)
            try ModelManager.restorePersonalModels(support: base)
            XCTAssertEqual(try Data(contentsOf: copy), Data([1]))
        }
    }

    @MainActor
    func testHomeRouteDoesNotRequireAccessibility() {
        XCTAssertEqual(DictationPipeline.hotkeyDestination(active: true, page: .home), .scratch)
        XCTAssertEqual(DictationPipeline.hotkeyDestination(active: false, page: .home), .paste)
    }
}
