import AppKit
import XCTest
@testable import Claudio

/// The clipboard around a ⌘V, on a pasteboard of its own: put back when an
/// app took the text, left holding it when none did.
@MainActor
final class PasteOfferTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: .init("claudio-tests-\(UUID().uuidString)"))
        pasteboard.setText("before")
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
    }

    /// Sends "dictated" with the clipboard of before to put back, and plays
    /// what the app in front does on the keystroke.
    private func send(keystroke: () -> Void) async -> PasteOutcome {
        await PasteBack.send("dictated", restoring: PasteboardSnapshot.capture(from: pasteboard), on: pasteboard,
                             within: .milliseconds(60), restoreDelay: .milliseconds(10), keystroke: keystroke)
    }

    func testAFieldThatTakesTheTextGetsTheClipboardOfBeforePutBack() async {
        var pasted: String?
        let outcome = await send { pasted = pasteboard.string(forType: .string) }
        XCTAssertEqual(pasted, "dictated")
        XCTAssertEqual(outcome, .taken)
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    /// The whole point: no field had the cursor, and the next ⌘V pastes the
    /// text. Written for good, it is no longer marked as passing through.
    func testATextNoFieldTookStaysOnTheClipboard() async {
        let outcome = await send {}
        XCTAssertEqual(outcome, .ready)
        XCTAssertEqual(pasteboard.string(forType: .string), "dictated")
        XCTAssertEqual(pasteboard.types?.contains(PasteOffer.transientType), false)
    }

    /// Looking at what the clipboard holds, to enable a menu item, is no
    /// paste: only reading the text is.
    func testLookingAtTheTypesIsNoPaste() async {
        let outcome = await send { XCTAssertEqual(pasteboard.types?.contains(.string), true) }
        XCTAssertEqual(outcome, .ready)
    }

    /// Nor is Claudio putting the clipboard aside for the next dictation,
    /// which then puts the text back rather than an empty promise.
    func testClaudiosOwnSnapshotIsNoPaste() async {
        var aside: PasteboardSnapshot?
        let outcome = await send { aside = PasteboardSnapshot.capture(from: pasteboard) }
        XCTAssertEqual(outcome, .ready)

        aside?.restore(to: pasteboard, ifUnchangedSince: pasteboard.changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "dictated")
        XCTAssertEqual(pasteboard.types?.contains(PasteOffer.transientType), false)
    }

    /// Nor does it spoil the paste it comes before: a slow app still reads
    /// the text after it.
    func testAnAppReadingAfterClaudiosSnapshotIsAPaste() async {
        let outcome = await send {
            _ = PasteboardSnapshot.capture(from: pasteboard)
            XCTAssertEqual(pasteboard.string(forType: .string), "dictated")
        }
        XCTAssertEqual(outcome, .taken)
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    /// A second dictation right behind a paste that landed puts aside what
    /// the user had copied, not the first dictation.
    func testASnapshotRightAfterAPasteIsTheUsersClipboard() async {
        var aside: PasteboardSnapshot?
        _ = await send {
            _ = pasteboard.string(forType: .string)
            aside = PasteboardSnapshot.capture(from: pasteboard)
        }
        pasteboard.setText("something else")
        aside?.restore(to: pasteboard, ifUnchangedSince: pasteboard.changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    /// A secret another app marked as passing through comes back marked: the
    /// clipboard histories must go on ignoring it.
    func testAMarkSetByAnotherAppIsPutBackToo() async {
        let item = NSPasteboardItem()
        item.setString("secret", forType: .string)
        item.setData(Data(), forType: PasteOffer.transientType)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        _ = await send { _ = pasteboard.string(forType: .string) }
        XCTAssertEqual(pasteboard.string(forType: .string), "secret")
        XCTAssertEqual(pasteboard.types?.contains(PasteOffer.transientType), true)
    }

    func testACopyMadeMeanwhileWins() async {
        let outcome = await send { pasteboard.setText("copied") }
        XCTAssertEqual(outcome, .replaced)
        XCTAssertEqual(pasteboard.string(forType: .string), "copied")
    }

    /// Without a clipboard to put back, the text stays whoever took it.
    func testWithNothingToPutBackTheTextStays() async {
        let outcome = await PasteBack.send("dictated", restoring: nil, on: pasteboard, within: .milliseconds(60),
                                           restoreDelay: .milliseconds(10)) {
            _ = pasteboard.string(forType: .string)
        }
        XCTAssertEqual(outcome, .taken)
        XCTAssertEqual(pasteboard.string(forType: .string), "dictated")
    }
}
