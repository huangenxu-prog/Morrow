import Foundation

@main
struct OutboxJournalTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PChatJournalTest-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = OutboxJournal(directory: root)
        check(try! journal.open().isEmpty, "Fresh journal must be empty")
        let text = OutboxPart(id: UUID().uuidString, kind: "text", replyTo: nil, body: "离线测试")
        var audio = OutboxPart(id: UUID().uuidString, kind: "audio", replyTo: text.id, body: nil, duration: 2.5, samples: [0.2,0.8])
        let raw = Data([1,2,3,4])
        try journal.stage(raw, id: audio.id)
        try journal.write([text,audio])
        let reopened = OutboxJournal(directory: root)
        check(try! reopened.open() == [text,audio], "Restart must preserve order, body, reply target and IDs")
        check(try! Data(contentsOf: reopened.mediaURL(audio.id)) == raw, "Restart must preserve staged attachment")
        audio.body = "{\"media\":\"abc\",\"duration\":2.5,\"samples\":[0.2,0.8]}"
        try reopened.write([audio])
        check(try! reopened.open() == [audio], "Acknowledged text must not be restored; uploaded audio state must survive")
        let orphan = UUID().uuidString
        try reopened.stage(raw, id: orphan)
        reopened.cleanOrphans(keeping: [audio])
        check(!FileManager.default.fileExists(atPath: reopened.mediaURL(orphan).path), "Uncommitted media should be cleaned")
        check(FileManager.default.fileExists(atPath: reopened.mediaURL(audio.id).path), "Pending media must be preserved")
        try reopened.write([])
        reopened.cleanOrphans(keeping: [])
        check(try! reopened.open().isEmpty, "Local discard must persist")
        check(!FileManager.default.fileExists(atPath: reopened.mediaURL(audio.id).path), "Local discard must remove pending media")
        try reopened.write([text,text])
        do {
            _ = try reopened.open()
            fatalError("Duplicate identity should be rejected")
        } catch { }
        try Data("corrupt".utf8).write(to: root.appendingPathComponent("queue.json"))
        do {
            _ = try reopened.open()
            fatalError("Corrupt manifest must not be treated as an empty queue")
        } catch { }
        print("PASS: outbox order, identity, attachment bytes, uploaded state, orphan cleanup, discard and corrupt manifest rejection")
    }
}
