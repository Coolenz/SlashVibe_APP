import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for snapshot transactions, fragments and results. Vectors are shared with the firmware side; the list is in `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBSnapshotCodecTests {
    struct Vector: Decodable {
        let name: String
        let payloadHex: String

        private enum CodingKeys: String, CodingKey {
            case name
            case payloadHex = "payload_hex"
        }
    }

    private static let codec = USBSnapshotCodec()
    private static let capacity = 32
    private static let cardID = "session-a"
    private static let taskID = TaskCardInteractionIdentifiers.taskID(for: cardID)
    /// Task number used in the shared vectors.
    private static let vectorTaskID: UInt64 = 42
    private static let fullDigest: UInt32 = 0x16c6_41d6
    private static let deltaDigest: UInt32 = 0xdaa2_126e

    @Test
    func fullTransactionAndFirstFragmentMatchTheSharedVector() throws {
        let transaction = try Self.makeTransaction(1, Self.card(elapsed: 12), previous: nil)
        let frame = try Self.vector("snapshot_full_task42")

        #expect(transaction.mode == .full)
        #expect(transaction.baseVersion == 0 && transaction.targetVersion == 1)
        #expect(transaction.resultingState.resultDigest == transaction.resultDigest)
        #expect(transaction.resultDigest == Self.canonicalDigest(transaction.payload))

        let retargeted = Self.retargeted(transaction.payload, digest: Self.canonicalDigest)
        #expect(retargeted == Self.transaction(of: frame))

        let frames = USBSnapshotFragmenter.makeFrames(for: transaction)
        let first = try #require(frames.first)
        var body = Data([USBDeviceBusinessType.snapshotFragment.rawValue])
        body.append(Self.retargeted(
            first.payload, headerLength: USBSnapshotFragmenter.headerLength, digest: Self.canonicalDigest))
        #expect(frames.count == 1 && first.sequence == 1 && first.chunkIndex == 0 && first.chunkCount == 1)
        #expect(body == frame)
    }

    @Test
    func deltaCarriesOnlyTheChangedFieldFromTheAcknowledgedVersion() throws {
        let full = try Self.makeTransaction(1, Self.card(elapsed: 12), previous: nil)
        let delta = try Self.makeTransaction(2, Self.card(elapsed: 13), previous: full.resultingState)
        let vectorDelta = Self.transaction(of: try Self.vector("snapshot_delta_elapsed_only"))

        #expect(delta.mode == .delta)
        #expect(delta.baseVersion == 1 && delta.targetVersion == 2)
        #expect(Self.operationCodes(delta.payload) == [.updateTask])
        let update = try #require(Self.operationBodies(delta.payload).first)
        let expected = Self.littleEndian(Self.taskID) + Self.littleEndian(2, 4) + Data([3, 4, 0, 13, 0, 0, 0])
        #expect(update == expected)
        // The incremental digest targets the post-commit state: the full record's version is changed to 2 and the elapsed time to 13.
        let record = try #require(Self.operationBodies(full.payload).first)
        #expect(delta.resultDigest == Self.postCommitDigest(record: record, elapsed: 13))
        // After swapping in the vector's task number 42, the digest and the whole-transaction CRC are byte-for-byte equal to the vector.
        let vectorDigest = Self.postCommitDigest(
            record: Self.littleEndian(Self.vectorTaskID) + record.dropFirst(8), elapsed: 13)
        #expect(vectorDigest == Self.deltaDigest)
        #expect(Self.retargeted(delta.payload) { _ in vectorDigest } == vectorDelta)
    }

    @Test
    func taskProviderUsesTheV6CodeOnCreationAndWhenItChanges() throws {
        var card = Self.card()
        card.providerCode = .grokBot
        let full = try Self.makeTransaction(1, card, previous: nil)
        let added = try #require(Self.operationBodies(full.payload).first)
        #expect(Self.field(1, in: added) == Data([0x0D]))

        card.providerCode = .codexApp
        let delta = try Self.makeTransaction(2, card, previous: full.resultingState)
        #expect(Self.operationCodes(delta.payload) == [.updateTask])
        let updated = try #require(Self.operationBodies(delta.payload).first)
        #expect(Self.field(1, in: updated) == Data([0x05]))
    }

    @Test
    func unchangedContentProducesNoTransaction() throws {
        let full = try Self.makeTransaction(1, Self.card(), previous: nil)
        let same = try Self.codec.makeTransaction(
            snapshot: Self.snapshot(2, [Self.card()], selected: Self.cardID),
            previous: full.resultingState, snapshotNumber: 2, taskCapacity: Self.capacity)
        #expect(same == nil)
    }

    @Test
    func deltaOrdersRemovalsAdditionsOrderAndSelection() throws {
        let first = Self.card(id: "session-a")
        let second = Self.card(id: "session-b")
        let third = Self.card(id: "session-c")
        let before = try Self.makeTransaction(
            1, cards: [first, second], selected: "session-a", previous: nil)
        let after = try Self.makeTransaction(
            2, cards: [second, third], selected: "session-c", previous: before.resultingState)

        #expect(after.mode == .delta)
        #expect(Self.operationCodes(after.payload) == [.removeTask, .addTask, .order, .selection])
        #expect(after.resultingState.order == [
            TaskCardInteractionIdentifiers.taskID(for: "session-b"),
            TaskCardInteractionIdentifiers.taskID(for: "session-c"),
        ])
        #expect(after.resultingState.selectedTaskID == TaskCardInteractionIdentifiers.taskID(for: "session-c"))
    }

    @Test
    func openOnMacIsCarriedByField8AndClearedWithAnEmptyField() throws {
        let waitingID: UInt64 = 0x0102_0304_0506_0708
        let withInteraction = try Self.makeTransaction(
            1, Self.card(interaction: TaskCardInteractionSnapshot(
                kind: .hostHandoff, waitingID: waitingID, question: "Open on Mac", options: [])),
            previous: nil)
        let task = try #require(withInteraction.resultingState.tasks[Self.taskID])
        let question = Data("Open on Mac".utf8)
        var expectedField = Self.littleEndian(waitingID)
        expectedField += Data([4, 4, UInt8(question.count), 0])
        expectedField += question
        expectedField += Data([0])
        #expect(task.fields[8] == expectedField)

        let cleared = try Self.makeTransaction(2, Self.card(), previous: withInteraction.resultingState)
        let update = try #require(Self.operationBodies(cleared.payload).first)
        // Omitted fields are kept by the device; field 8 must be written with zero length to be cleared.
        #expect(update == Self.littleEndian(Self.taskID) + Self.littleEndian(2, 4) + Data([8, 0, 0]))

        // A plain-text question also has zero options and right-swipe opens on the Mac; the question-type byte is 3.
        let freeText = try Self.makeTransaction(
            1, Self.card(interaction: TaskCardInteractionSnapshot(
                kind: .hostHandoff, waitingID: waitingID, question: "why", options: [],
                waiting: TaskCardWaitingPresentation(questionType: .freeText, rightAction: .openOnMac))),
            previous: nil)
        let freeTextTask = try #require(freeText.resultingState.tasks[Self.taskID])
        let expected = Self.littleEndian(waitingID) + Data([3, 4, 3, 0]) + Data("why".utf8) + Data([0])
        #expect(freeTextTask.fields[8] == expected)
    }

    @Test
    func textIsCutToTheDeviceLimitsOnCharacterBoundaries() throws {
        let title = String(repeating: "\u{6574}", count: 21) + String(repeating: "x", count: 60)  // Chinese test text (multi-byte UTF-8 / vector content), escaped
        let card = TaskCardSnapshot(
            id: Self.cardID, providerCode: .codexApp, title: title, boardState: .error,
            progressText: String(repeating: "\u{6574}", count: 100),  // Chinese test text (multi-byte UTF-8 / vector content), escaped
            promptText: "a\u{0}b", replyText: String(repeating: "r", count: 5000), elapsedSeconds: -5)
        let transaction = try Self.makeTransaction(1, card, previous: nil)
        let task = try #require(transaction.resultingState.tasks[Self.taskID])

        let titleBytes = try #require(task.fields[4])
        #expect(titleBytes.count == 64)
        #expect(String(data: titleBytes, encoding: .utf8) == String(repeating: "\u{6574}", count: 21) + "x")
        // When the limit falls in the middle of a multi-byte character, back off to the previous complete character.
        #expect(task.fields[5] == Data(String(repeating: "\u{6574}", count: 42).utf8))
        #expect(task.fields[7]?.count == 4096)
        #expect(task.fields[6] == Data("ab".utf8))
        #expect(task.fields[3] == Data([0, 0, 0, 0]))
    }

    @Test
    func waitingQuestionAndOtherDraftMatchTheSharedVector() throws {
        let interaction = TaskCardInteractionSnapshot(
            kind: .waiting, waitingID: 55, question: "why",
            options: [
                TaskCardInteractionOptionSnapshot(id: 1, label: "A", kind: .normal),
                TaskCardInteractionOptionSnapshot(id: 2, label: "B", kind: .normal),
                TaskCardInteractionOptionSnapshot(id: 3, label: "C", kind: .normal),
                TaskCardInteractionOptionSnapshot(id: 4, label: "D", kind: .normal),
                TaskCardInteractionOptionSnapshot(id: 5, label: "E", kind: .normal),
                TaskCardInteractionOptionSnapshot(id: 6, label: "Other", kind: .other),
            ],
            waiting: TaskCardWaitingPresentation(
                questionType: .multipleChoice, rightAction: .submitGroup,
                allowsPreviousQuestion: true,
                draft: TaskCardWaitingDraft(
                    selectedOptionIDs: [1, 3, 6],
                    other: TaskCardOtherDraft(round: 19, text: "\u{79BB}\u{7EBF}"))))  // Chinese test text (multi-byte UTF-8 / vector content), escaped
        let card = TaskCardSnapshot(
            id: Self.cardID, providerCode: .claudeCode, title: "\u{4EFB}\u{52A1}", boardState: .input,  // Chinese test text (multi-byte UTF-8 / vector content), escaped
            progressText: "", replyText: "", interaction: interaction, elapsedSeconds: 13)
        let transaction = try Self.makeTransaction(4, card, previous: nil)
        let task = try #require(transaction.resultingState.tasks[Self.taskID])
        let vectorRecord = try #require(Self.operationBodies(
            Self.transaction(of: try Self.vector("snapshot_restore_other_draft"))).first)

        #expect(task.fields[8] == Self.field(8, in: vectorRecord))
        // The draft is sent with the question and takes part in the result digest.
        #expect(transaction.resultDigest == Self.canonicalDigest(transaction.payload))
    }

    @Test
    func boardBeyondTheDeviceCapacityAndNonBoardModesAreRejected() {
        let cards = (0..<33).map { Self.card(id: "session-\($0)") }
        #expect(throws: USBSnapshotError.taskCapacityExceeded(required: 33, capacity: 32)) {
            try Self.codec.makeTransaction(
                snapshot: Self.snapshot(1, cards, selected: nil),
                previous: nil, snapshotNumber: 1, taskCapacity: 32)
        }
        #expect(throws: USBSnapshotError.unsupportedMode) {
            try Self.codec.makeTransaction(
                snapshot: DisplaySnapshot(sequence: 1, mode: .audioWaveform),
                previous: nil, snapshotNumber: 1, taskCapacity: Self.capacity)
        }
    }

    @Test
    func fragmentsCarryASixteenByteHeaderAndAtMost256BytesEach() throws {
        let card = TaskCardSnapshot(
            id: Self.cardID, providerCode: .codexApp, title: "t", boardState: .run, progressText: "",
            replyText: String(repeating: "x", count: 1300))
        let transaction = try Self.makeTransaction(7, card, previous: nil)
        let frames = USBSnapshotFragmenter.makeFrames(for: transaction)
        let total = transaction.payload.count
        let count = (total + 255) / 256

        #expect(frames.count == count)
        let assembled = frames.reduce(into: Data()) {
            $0.append($1.payload.dropFirst(USBSnapshotFragmenter.headerLength))
        }
        #expect(assembled == transaction.payload)
        for (index, frame) in frames.enumerated() {
            let isLast = index == count - 1
            let expectedBytes = isLast ? total - 256 * (count - 1) : 256
            #expect(frame.kind == .displaySnapshotFrame)
            #expect(frame.sequence == 7 && frame.chunkIndex == index && frame.chunkCount == count)
            #expect(frame.payload.count == USBSnapshotFragmenter.headerLength + expectedBytes)
            var header = Self.littleEndian(UInt64(7))
            header += Self.littleEndian(UInt64(index), 2)
            header += Self.littleEndian(UInt64(count), 2)
            header += Self.littleEndian(UInt64(total), 4)
            #expect(frame.payload.prefix(USBSnapshotFragmenter.headerLength) == header[...])
        }
    }

    @Test
    func resultsDecodeFromTheSharedVectorsAndRejectWrongLengths() throws {
        let committed = try #require(USBSnapshotResult(body: try Self.vector("snapshot_full_ack")))
        #expect(committed.snapshotNumber == 1)
        #expect(committed.outcome == .committed(version: 1, digest: Self.fullDigest, duplicate: false))

        var duplicated = try Self.vector("snapshot_delta_ack")
        duplicated[duplicated.index(before: duplicated.endIndex)] = 1
        #expect(USBSnapshotResult(body: duplicated)?.outcome
            == .committed(version: 2, digest: Self.deltaDigest, duplicate: true))

        var rejectedBody = Data([USBDeviceBusinessType.snapshotRejected.rawValue])
        rejectedBody += Self.littleEndian(UInt64(9))
        rejectedBody += Data([USBSnapshotRejectReason.baselineMismatch])
        #expect(USBSnapshotResult(body: rejectedBody)
            == USBSnapshotResult(snapshotNumber: 9, outcome: .rejected(reason: 1)))

        #expect(USBSnapshotResult(body: try Self.vector("snapshot_full_ack").dropLast()) == nil)
        #expect(USBSnapshotResult(body: rejectedBody.dropLast()) == nil)
        #expect(USBSnapshotResult(body: try Self.vector("snapshot_full_task42")) == nil)
    }

    // MARK: - Construction and comparison helpers

    private static func card(
        elapsed: Int = 0,
        interaction: TaskCardInteractionSnapshot? = nil,
        id: String = cardID
    ) -> TaskCardSnapshot {
        TaskCardSnapshot(
            id: id, providerCode: .claudeCode, title: "\u{4EFB}\u{52A1}", boardState: .run, progressText: "",  // Chinese test text (multi-byte UTF-8 / vector content), escaped
            promptText: "", replyText: "", interaction: interaction, elapsedSeconds: elapsed)
    }

    private static func snapshot(
        _ sequence: UInt64, _ cards: [TaskCardSnapshot], selected: String?
    ) -> DisplaySnapshot {
        DisplaySnapshot(
            sequence: sequence, mode: .multiTaskBoard,
            taskBoard: TaskBoardSnapshot(cards: cards, selectedCardID: selected))
    }

    private static func makeTransaction(
        _ number: UInt64,
        _ card: TaskCardSnapshot,
        previous: USBSnapshotState?
    ) throws -> USBSnapshotTransaction {
        try #require(try codec.makeTransaction(
            snapshot: snapshot(number, [card], selected: card.id),
            previous: previous, snapshotNumber: number, taskCapacity: capacity))
    }

    private static func makeTransaction(
        _ number: UInt64,
        cards: [TaskCardSnapshot],
        selected: String?,
        previous: USBSnapshotState?
    ) throws -> USBSnapshotTransaction {
        try #require(try codec.makeTransaction(
            snapshot: snapshot(number, cards, selected: selected),
            previous: previous, snapshotNumber: number, taskCapacity: capacity))
    }

    private static func vector(_ name: String) throws -> Data {
        let data = try Data(contentsOf: DeviceProtocolFixturePaths.url(named: "usb-pw-hdlc-v1-vectors.json"))
        let vectors = try JSONDecoder().decode([Vector].self, from: data)
        let hex = try #require(vectors.first { $0.name == name }?.payloadHex)
        let digits = Array(hex)
        return Data(stride(from: 0, to: digits.count, by: 2).compactMap {
            UInt8(String(digits[$0]) + String(digits[$0 + 1]), radix: 16)
        })
    }

    /// The vector's fragment body with the type number and the 16-byte fragment header removed.
    private static func transaction(of frame: Data) -> Data {
        Data(frame.dropFirst(1 + USBSnapshotFragmenter.headerLength))
    }

    /// Replace the task number computed by the codec with the vector's 42, and rewrite the result digest and whole-transaction CRC via `digest`.
    /// `headerLength` is the number of bytes before the transaction body; `digest` receives the transaction body with the task number already swapped.
    private static func retargeted(
        _ payload: Data,
        headerLength: Int = 0,
        digest: (Data) -> UInt32
    ) -> Data {
        var body = Data(payload)
        let mine = littleEndian(taskID)
        let theirs = littleEndian(vectorTaskID)
        var index = headerLength + USBSnapshotTransaction.headerLength
        while index + 8 <= body.count - 4 {
            if body[index..<(index + 8)].elementsEqual(mine) {
                body.replaceSubrange(index..<(index + 8), with: theirs)
                index += 8
            } else {
                index += 1
            }
        }
        let digestOffset = headerLength + 18
        let resultDigest = digest(Data(body.dropFirst(headerLength)))
        body.replaceSubrange(digestOffset..<(digestOffset + 4), with: littleEndian(UInt64(resultDigest), 4))
        // The whole-transaction CRC covers only the transaction bytes, not the fragment header.
        let transaction = Data(body.dropFirst(headerLength))
        body.replaceSubrange(
            (body.count - 4)..<body.count,
            with: littleEndian(UInt64(CRC32.checksum(transaction.dropLast(4))), 4))
        return body
    }

    /// Normalized post-commit digest, not going through the codec: `record` is the operation-1 body of this task in the full transaction,
    /// version changed to 2 and elapsed field changed to `elapsed`; sorting and selection follow it.
    private static func postCommitDigest(record: Data, elapsed: UInt32) -> UInt32 {
        var changed = record
        changed.replaceSubrange(8..<12, with: littleEndian(UInt64(2), 4))
        changed.replaceSubrange(23..<27, with: littleEndian(UInt64(elapsed), 4))
        let task = changed.prefix(8)
        var canonical = Data([1]) + littleEndian(UInt64(changed.count), 4) + changed
        canonical += Data([4, 8, 0, 0, 0]) + task
        canonical += Data([5, 8, 0, 0, 0]) + task
        return CRC32.checksum(canonical)
    }

    /// Normalized digest independent of the codec: every task in the full transaction is already a complete operation 1,
    /// put back in place by operation type and re-concatenated. `transaction` is the transaction body without the fragment header.
    private static func canonicalDigest(_ transaction: Data) -> UInt32 {
        let body = Data(transaction.dropLast(4))
        var canonical = Data()
        for code: UInt8 in [1, 4, 5, 6, 7] {
            for (operation, bytes) in operations(body.dropFirst(USBSnapshotTransaction.headerLength)) where operation == code {
                canonical.append(code)
                canonical += littleEndian(UInt64(bytes.count), 4)
                canonical.append(bytes)
            }
        }
        return CRC32.checksum(canonical)
    }

    private static func operationCodes(_ payload: Data) -> [USBSnapshotOperation] {
        operations(payload.dropFirst(USBSnapshotTransaction.headerLength)).map { USBSnapshotOperation(rawValue: $0.operation)! }
    }

    private static func operationBodies(_ payload: Data) -> [Data] {
        operations(payload.dropFirst(USBSnapshotTransaction.headerLength)).map(\.bytes)
    }

    private static func operations(_ slice: Data) -> [(operation: UInt8, bytes: Data)] {
        // The slice keeps its indices; first reset it to a body starting from 0.
        let body = Data(slice)
        var offset = 0
        var result: [(operation: UInt8, bytes: Data)] = []
        while offset + 5 <= body.count {
            let length = (0..<4).reduce(0) { $0 + Int(body[offset + 1 + $1]) << (8 * $1) }
            result.append((body[offset], Data(body[(offset + 5)..<(offset + 5 + length)])))
            offset += 5 + length
        }
        return result
    }

    private static func littleEndian(_ value: UInt64, _ count: Int = 8) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) })
    }

    /// Fetch a field's content by number from a task record (the body of operation 1 or 2).
    private static func field(_ id: UInt8, in record: Data) -> Data? {
        var offset = 12
        while offset + 3 <= record.count {
            let fieldID = record[offset]
            let length = Int(record[offset + 1]) | (Int(record[offset + 2]) << 8)
            guard offset + 3 + length <= record.count else { return nil }
            if fieldID == id { return Data(record[(offset + 3)..<(offset + 3 + length)]) }
            offset += 3 + length
        }
        return nil
    }
}
