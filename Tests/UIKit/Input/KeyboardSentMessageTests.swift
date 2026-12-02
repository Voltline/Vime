import XCTest

@MainActor
final class KeyboardSentMessageTests: XCTestCase {
    func testFieldEmptiedByTheHostIsASentMessage() {
        let memory = KeyboardSentMessage()
        memory.observe(document: "chat", before: "今天晚上一起吃饭吗", after: "", ownDeletion: false, now: 0)
        memory.observe(document: "chat", before: "", after: "", ownDeletion: false, now: 1)
        XCTAssertEqual(memory.text(now: 2), "今天晚上一起吃饭吗")
    }

    func testVimesOwnDeletionIsNotASentMessage() {
        let memory = KeyboardSentMessage()
        memory.observe(document: "chat", before: "好", after: "", ownDeletion: false, now: 0)
        memory.observe(document: "chat", before: "", after: "", ownDeletion: true, now: 1)
        XCTAssertNil(memory.text(now: 2))
    }

    func testTextAfterTheCaretOrRedactedContextIsNotASend() {
        let memory = KeyboardSentMessage()
        memory.observe(document: "notes", before: "开头", after: "后面还有字", ownDeletion: false, now: 0)
        memory.observe(document: "notes", before: "", after: "", ownDeletion: false, now: 1)
        XCTAssertNil(memory.text(now: 2))
        memory.observe(document: "notes", before: "开头", after: "", ownDeletion: false, now: 3)
        memory.observe(document: "notes", before: nil, after: nil, ownDeletion: false, now: 4)
        XCTAssertNil(memory.text(now: 5))
    }

    func testForgottenInAnotherFieldAfterTheLifetimeAndOnForget() {
        let memory = KeyboardSentMessage()
        func send(at time: TimeInterval) {
            memory.observe(document: "chat", before: "收到", after: "", ownDeletion: false, now: time)
            memory.observe(document: "chat", before: "", after: "", ownDeletion: false, now: time)
        }
        send(at: 0)
        XCTAssertNil(memory.text(now: KeyboardSentMessage.lifetime + 1))
        send(at: 1000)
        memory.observe(document: "other", before: "", after: "", ownDeletion: false, now: 1001)
        memory.observe(document: "chat", before: "", after: "", ownDeletion: false, now: 1002)
        XCTAssertNil(memory.text(now: 1003))
        send(at: 2000)
        memory.forget()
        XCTAssertNil(memory.text(now: 2001))
    }

    func testKeepsOnlyTheEndOfALongMessage() {
        let memory = KeyboardSentMessage()
        let long = String(repeating: "长", count: 100) + "结尾"
        memory.observe(document: "chat", before: long, after: "", ownDeletion: false, now: 0)
        memory.observe(document: "chat", before: "", after: "", ownDeletion: false, now: 0)
        XCTAssertEqual(memory.text(now: 1)?.count, KeyboardSentMessage.limit)
        XCTAssertEqual(memory.text(now: 1)?.hasSuffix("结尾"), true)
    }

    func testGenerationContextIsTheLastSentenceThenAComma() {
        XCTAssertEqual(KeyboardSentMessage.generationContext(after: "到了。你在哪"), "你在哪，")
        XCTAssertEqual(KeyboardSentMessage.generationContext(after: "明天见！"), "明天见，")
        XCTAssertEqual(KeyboardSentMessage.generationContext(after: "。。。"), "")
    }
}
