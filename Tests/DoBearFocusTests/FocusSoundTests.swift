import DoBearCore
import XCTest
@testable import DoBearFocus

/// Plays at no volume, so nothing is heard.
@MainActor final class FocusSoundTests: XCTestCase {
    /// Plugging in headphones makes macOS stop the sound. It stayed off for the rest of the session.
    func testTheSoundComesBackAfterTheOutputChanges() throws {
        let sounds = FocusSounds(), now = Date()
        sounds.volume = 0
        sounds.play(.brownNoise)
        try XCTSkipUnless(sounds.engine.isRunning, "This Mac has no sound output")
        sounds.engine.stop()
        sounds.keepPlaying(now: now)
        XCTAssertTrue(sounds.engine.isRunning)
        XCTAssertTrue(sounds.bed.isPlaying)
        sounds.stop()
        sounds.engine.stop()
        sounds.keepPlaying(now: now + 10)
        XCTAssertFalse(sounds.engine.isRunning, "Paused or over: it stays quiet")
    }
}
