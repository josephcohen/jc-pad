import XCTest

/// Remembered voices (2026-11-25), pure: cosine similarity; one-to-one recognition only above the
/// threshold and ahead of the next candidate on both sides by the margin; the running average,
/// its cap and corrections; names (cleaned, reserved labels, taken names); the cap of 20 voices;
/// and the store (written, read, a build-180 file read as his entry, excluded from backup, one
/// forgotten, all forgotten). Synthetic vectors only.
final class VoiceprintTests: XCTestCase {
    private let a = SpeakerLabelFixture.voiceA, b = SpeakerLabelFixture.voiceB, again = SpeakerLabelFixture.voiceAAgain
    private let epoch = Date(timeIntervalSince1970: 0)

    private func person(_ vector: [Float], name: String = "", isMe: Bool = false, count: Int = 1, updated: Date = Date(timeIntervalSince1970: 0)) -> RememberedVoice {
        RememberedVoice(id: UUID(), name: name, isMe: isMe, vector: VoiceprintMath.normalized(vector), count: count, updated: updated)
    }

    func testCosine() {
        XCTAssertEqual(VoiceprintMath.cosine(a, a), 1, accuracy: 1e-6)
        XCTAssertEqual(VoiceprintMath.cosine(a, a.map { $0 * 3 }), 1, accuracy: 1e-6, "scale does not matter")
        XCTAssertEqual(VoiceprintMath.cosine([1, 0], [0, 1]), 0, accuracy: 1e-9)
        XCTAssertEqual(VoiceprintMath.cosine([1, 0], [-1, 0]), -1, accuracy: 1e-9)
        XCTAssertEqual(VoiceprintMath.cosine([1, 0], [1, 0, 0]), 0, "different sizes")
        XCTAssertEqual(VoiceprintMath.cosine([0, 0], [1, 0]), 0, "no length")
        XCTAssertGreaterThan(VoiceprintMath.cosine(a, again), 0.95)
        XCTAssertLessThan(VoiceprintMath.cosine(a, b), 0.35)
    }

    /// One voice, one person: the threshold, then the margin on the voice's side.
    func testRecognitionNeedsTheThresholdAndTheMargin() {
        let me = person(a, isMe: true)
        let voices = ["S1": again, "S2": b]
        XCTAssertEqual(VoiceprintMath.assign(voices, to: [me]), ["S1": me.id])
        XCTAssertEqual(VoiceprintMath.assign(voices, to: []), [:], "nobody remembered: ask")
        XCTAssertEqual(VoiceprintMath.assign(voices, to: [me], threshold: 0.999), [:], "below the threshold: ask")
        // Two voices about as like the print: no pick, whatever the threshold.
        let middle = person(zip(VoiceprintMath.normalized(a), VoiceprintMath.normalized(b)).map { $0 + $1 }, isMe: true)
        XCTAssertEqual(VoiceprintMath.assign(["S1": a, "S2": b], to: [middle], threshold: 0.1), [:])
        XCTAssertEqual(VoiceprintMath.assign(["S1": a, "S2": b], to: [middle], threshold: 0.1, margin: 0).count, 1, "the margin is what refuses it")
        XCTAssertEqual(VoiceprintMath.assign(["S1": again], to: [me]), ["S1": me.id], "one voice: the threshold alone")
    }

    /// One to one: two remembered people too alike to tell apart → neither; one voice that
    /// matches two people → nobody; the owner and a named person in one recording → both.
    func testRecognitionIsOneToOne() {
        // Two people almost the same voice: the voice is not clearly either.
        let ana = person(a, name: "Ana"), anaToo = person(again, name: "Bea")
        XCTAssertGreaterThan(VoiceprintMath.cosine(a, again), VoiceprintMath.threshold)
        XCTAssertEqual(VoiceprintMath.assign(["S1": a, "S2": b], to: [ana, anaToo]), [:], "two people too close: neither")
        // Two voices both like one person: that person goes to neither.
        XCTAssertEqual(VoiceprintMath.assign(["S1": a, "S2": again], to: [ana]), [:], "one person, two voices alike: neither")
        // The owner and a named person in one recording.
        let me = person(again, isMe: true), carol = person(b, name: "Carol")
        XCTAssertEqual(VoiceprintMath.assign(["S1": a, "S2": b], to: [me, carol]), ["S1": me.id, "S2": carol.id])
        // A person not in the recording is matched to nobody, and nobody else is pushed onto them.
        let third: [Float] = [0, 0, 0, 0, 0, 0, 1, -1]
        XCTAssertEqual(VoiceprintMath.assign(["S1": a, "S2": third], to: [me, carol]), ["S1": me.id])
    }

    func testTheRunningAverageItsCapAndCorrections() {
        let first = person(a, isMe: true)
        let second = first.learning(again, restart: false, now: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(second.count, 2)
        XCTAssertEqual(second.updated, Date(timeIntervalSince1970: 5))
        XCTAssertEqual(second.id, first.id)
        let expected = VoiceprintMath.normalized(zip(first.vector, VoiceprintMath.normalized(again)).map { ($0 + $1) / 2 })
        for (x, y) in zip(second.vector, expected) { XCTAssertEqual(x, y, accuracy: 1e-6) }
        // The cap: a long history counts as `cap` recordings, so a new one still moves it by 1/(cap+1).
        let long = person(a, count: 500)
        let moved = long.learning(b, restart: false, now: epoch)
        XCTAssertEqual(moved.count, 501)
        let capped = Float(VoiceprintMath.cap)
        let weighted = VoiceprintMath.normalized(zip(long.vector, VoiceprintMath.normalized(b)).map { ($0 * capped + $1) / (capped + 1) })
        for (x, y) in zip(moved.vector, weighted) { XCTAssertEqual(x, y, accuracy: 1e-6) }
        // A correction replaces: the voice starts again from the one he chose.
        let corrected = long.learning(b, restart: true, now: epoch)
        XCTAssertEqual(corrected.count, 1)
        XCTAssertEqual(corrected.vector, VoiceprintMath.normalized(b))
        XCTAssertEqual(corrected.name, long.name)
    }

    func testNames() {
        XCTAssertNil(VoiceName.problem("Ana", taken: []))
        XCTAssertEqual(VoiceName.cleaned("  **Dr. Ana**  "), "Dr. Ana", "cleaned as a transcript speaker")
        XCTAssertEqual(VoiceName.problem("", taken: []), "Enter a name.")
        XCTAssertEqual(VoiceName.problem("  ** ", taken: []), "Enter a name.")
        XCTAssertNil(VoiceName.problem(String(repeating: "a", count: 40), taken: []))
        XCTAssertEqual(VoiceName.problem(String(repeating: "a", count: 41), taken: []), "Use a name of 40 characters or fewer.")
        XCTAssertEqual(VoiceName.problem("me", taken: []), "Choose a different name: “Me” is your own label.")
        XCTAssertEqual(VoiceName.problem("Them", taken: []), "Choose a different name: “Them” is the label for a voice without a name.")
        XCTAssertEqual(VoiceName.problem("therapist", taken: []), "Choose a different name: “Therapist” is the label for a voice without a name.")
        XCTAssertEqual(VoiceName.problem("Speaker 2", taken: []), "Choose a different name: “Speaker 2” is the label for a voice without a name.")
        XCTAssertEqual(VoiceName.problem("speaker 17", taken: []), "Choose a different name: “Speaker 17” is the label for a voice without a name.")
        XCTAssertNil(VoiceName.problem("Speaker Jones", taken: []), "not a number")
        XCTAssertEqual(VoiceName.problem("ana", taken: ["Ana"]), "That name is already used for another voice.", "compared without case")
        XCTAssertNil(VoiceName.problem("Anna", taken: ["Ana"]))
    }

    /// At most 20 voices: past that the least recently updated person goes, never him.
    func testTheCapOfTwenty() {
        let me = person(a, isMe: true, updated: epoch)
        var set = RememberedVoices(version: "v1", voices: [me] + (1...20).map { person(b, name: "P\($0)", updated: Date(timeIntervalSince1970: Double($0))) })
        XCTAssertEqual(set.voices.count, 21)
        set.trim()
        XCTAssertEqual(set.voices.count, RememberedVoices.limit)
        XCTAssertNotNil(set.me, "his own voice is never dropped, even when it is the oldest")
        XCTAssertFalse(set.voices.contains { $0.name == "P1" }, "the least recently updated person went")
        XCTAssertEqual(set.listed.first?.title, "You")
        XCTAssertEqual(set.listed.dropFirst().first?.name, "P10", "then names alphabetically")
    }

    func testTheStoreWritesReadsAndForgets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-voiceprint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = URL(fileURLWithPath: "/tmp/Some Library")
        let store = VoiceprintStore(url: VoiceprintStore.url(for: library, in: root))
        XCTAssertEqual(store.url.deletingLastPathComponent().path, root.path)
        XCTAssertEqual(store.url.lastPathComponent, LibraryLocation.storageKey(for: library) + ".json", "per library key")
        XCTAssertFalse(store.exists)
        XCTAssertNil(store.load())
        let me = person(a, isMe: true, count: 3), ana = person(b, name: "Ana", count: 2)
        let saved = RememberedVoices(version: "v1", voices: [me, ana])
        try store.save(saved)
        XCTAssertTrue(store.exists)
        XCTAssertEqual(store.load(), saved)
        XCTAssertEqual(try store.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["format", "version", "voices"])
        XCTAssertEqual(json["format"] as? Int, RememberedVoices.currentFormat)
        let entries = try XCTUnwrap(json["voices"] as? [[String: Any]])
        XCTAssertEqual(Set(entries[0].keys), ["id", "name", "isMe", "vector", "count", "updated"], "numbers, a name and a version only")
        // Forget one: the other stays; the last one takes the file with it.
        try store.forget(ana.id)
        XCTAssertEqual(store.load()?.voices, [me])
        try store.forget(me.id)
        XCTAssertFalse(store.exists)
        // Forget all.
        try store.save(saved)
        try store.forget()
        XCTAssertFalse(store.exists)
        XCTAssertNoThrow(try store.forget(), "forgetting nothing is fine")
        XCTAssertNoThrow(try store.forget(UUID()))
        try Data("not json".utf8).write(to: store.url)
        XCTAssertNil(store.load(), "an unreadable file is no set")
    }

    /// A build-180 file (his voiceprint alone, no format number) reads as his entry.
    func testABuild180FileLoadsAsHisVoice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-voiceprint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = VoiceprintStore(url: root.appendingPathComponent("library.json"))
        let old = #"{"version":"community1-wespeaker-256@df2625ac","vector":[0.6,0.8],"count":4,"updated":786000000}"#
        try Data(old.utf8).write(to: store.url)
        let set = try XCTUnwrap(store.load())
        XCTAssertEqual(set.version, "community1-wespeaker-256@df2625ac")
        XCTAssertEqual(set.format, RememberedVoices.currentFormat)
        XCTAssertEqual(set.voices.count, 1)
        let me = try XCTUnwrap(set.me)
        XCTAssertEqual(me.name, "")
        XCTAssertEqual(me.vector, [0.6, 0.8])
        XCTAssertEqual(me.count, 4)
        XCTAssertEqual(me.updated, Date(timeIntervalSinceReferenceDate: 786_000_000))
        XCTAssertEqual(me.title, "You")
    }
}
