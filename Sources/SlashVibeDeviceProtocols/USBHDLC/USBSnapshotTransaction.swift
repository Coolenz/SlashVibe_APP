import Foundation
import SlashVibeDomain

/// One operation within a snapshot transaction.
public enum USBSnapshotOperation: UInt8, Sendable, Equatable {
    case addTask = 1
    case updateTask = 2
    case removeTask = 3
    case order = 4
    case selection = 5
    case tokenMetrics = 6
    case boardMetadata = 7
}

public enum USBSnapshotTransactionMode: UInt8, Sendable, Equatable {
    case full = 0
    case delta = 1
}

public enum USBSnapshotError: Error, Sendable, Equatable {
    case unsupportedMode
    case missingTaskBoard
    case duplicateStableTaskID(UInt64)
    case taskCapacityExceeded(required: Int, capacity: Int)
    case payloadTooLarge(Int)
}

/// The complete record of a task on the device: a mapping from field number to on-wire bytes.
/// Fields 1 to 7 are always present; field 8 exists when the card carries a question prompt or an "Open on Mac" interaction.
public struct USBSnapshotTask: Sendable, Equatable {
    public let taskID: UInt64
    public let taskVersion: UInt32
    public let fields: [UInt8: Data]
}

/// A dashboard state the device has committed. The next increment takes its version as the starting version, and the result digest is computed from it.
public struct USBSnapshotState: Sendable, Equatable {
    public let snapshotNumber: UInt64
    public let version: UInt32
    public let resultDigest: UInt32
    public let tasks: [UInt64: USBSnapshotTask]
    public let order: [UInt64]
    public let selectedTaskID: UInt64
    public let boardFlags: UInt16
    public let hiddenCount: UInt16
    /// Body of operation 6; nil when there are no metrics.
    public let tokenMetrics: Data?
}

/// The body of one snapshot transaction: header, operations and the CRC32 of the whole transaction.
/// Firmware: `sv_task_state_apply_v6` in `components/sv_hostlink_tasks/src/task_state_v6.c`.
public struct USBSnapshotTransaction: Sendable, Equatable {
    public static let version: UInt8 = 6
    /// Version, mode, snapshot number, starting version, target version and result digest.
    public static let headerLength = 22
    /// CRC32 of the whole transaction, covering all bytes before it.
    public static let trailerLength = 4
    public static let maximumPayloadLength = 256 * 1024
    /// Upper limit of adds, deletes and modifications combined in one transaction; when exceeded, the device replies with reason 3.
    public static let maximumMutations = 64

    public let mode: USBSnapshotTransactionMode
    public let snapshotNumber: UInt64
    public let baseVersion: UInt32
    public let targetVersion: UInt32
    public let resultDigest: UInt32
    public let payload: Data
    /// The state the device should have after this transaction is committed.
    public let resultingState: USBSnapshotState
}

public struct USBSnapshotCodec: Sendable {
    /// The on-wire limits of task fields come from the device's receive buffer. Over-length, embedded NUL or invalid UTF-8 all make the device reject the whole transaction,
    /// so the host app truncates when encoding.
    private enum TextLimit {
        static let title = 64
        static let progress = 128
        static let prompt = 160
        static let reply = 4096
        static let question = 320
        static let option = 128
        static let tokenName = 63
        static let tokenUnit = 15
        static let tokenSource = 31
    }

    /// Dashboard flags: bit 0 is global browsing, bit 1 indicates hidden tasks.
    private static let boardFlagGlobalBrowse: UInt16 = 1 << 0
    private static let boardFlagHasHidden: UInt16 = 1 << 1

    /// Upper limit on the option count of field 8; a navigation item that returns does not occupy an answer bit.
    private static let maximumAnswerOptions = 6
    /// Upper limit on the draft text of field 8, consistent with the body of `0x29`.
    private static let maximumDraftTextBytes = 1024
    /// Bit 7 of the right-swipe meaning byte indicates the previous editable question can be returned to.
    private static let previousQuestionFlag: UInt8 = 0x80

    /// Fixed length of the Token metrics row: version, row length and metric fields.
    private static let tokenRowFixedLength = 78

    private static let nul = "\u{0}"

    public init() {}

    /// Generates the next transaction. When `previous` is nil it sends a full snapshot; returns nil when the increment does not differ from the confirmed state.
    public func makeTransaction(
        snapshot: DisplaySnapshot,
        previous: USBSnapshotState?,
        snapshotNumber: UInt64,
        taskCapacity: Int
    ) throws -> USBSnapshotTransaction? {
        guard snapshot.mode == .multiTaskBoard || snapshot.mode == .blank else {
            throw USBSnapshotError.unsupportedMode
        }
        guard let board = snapshot.taskBoard else { throw USBSnapshotError.missingTaskBoard }
        guard board.cards.count <= taskCapacity else {
            throw USBSnapshotError.taskCapacityExceeded(required: board.cards.count, capacity: taskCapacity)
        }

        var tasks: [UInt64: USBSnapshotTask] = [:]
        var order: [UInt64] = []
        tasks.reserveCapacity(board.cards.count)
        order.reserveCapacity(board.cards.count)
        for card in board.cards {
            let taskID = TaskCardInteractionIdentifiers.taskID(for: card.id)
            guard taskID != 0, tasks[taskID] == nil else {
                throw USBSnapshotError.duplicateStableTaskID(taskID)
            }
            tasks[taskID] = Self.task(for: card, previous: previous?.tasks[taskID])
            order.append(taskID)
        }

        let content = StateContent(
            tasks: tasks,
            order: order,
            selectedTaskID: Self.selectedTaskID(board: board, tasks: tasks),
            boardFlags: Self.boardFlags(board),
            hiddenCount: Self.hiddenCount(board),
            tokenMetrics: board.tokenMetrics.flatMap(Self.tokenMetrics))
        if let previous, previous.content == content { return nil }

        let operations = Self.operations(for: content, previous: previous?.content)
        let isFull = operations.mode == .full
        let targetVersion = isFull ? 1 : previous!.version &+ 1
        return try Self.transaction(
            mode: operations.mode,
            snapshotNumber: snapshotNumber,
            baseVersion: isFull ? 0 : previous!.version,
            targetVersion: targetVersion,
            content: content,
            operations: operations.list)
    }

    // MARK: - Tasks

    private static func task(for card: TaskCardSnapshot, previous: USBSnapshotTask?) -> USBSnapshotTask {
        var fields: [UInt8: Data] = [
            1: Data([card.providerCode.rawValue]),
            2: Data([boardStateCode(card.boardState)]),
            3: USBBinaryCodec.uint32(UInt32(clamping: max(0, card.elapsedSeconds))),
            4: wireText(card.title, maxByteCount: TextLimit.title),
            5: wireText(card.progressText, maxByteCount: TextLimit.progress),
            6: wireText(card.promptText, maxByteCount: TextLimit.prompt),
            7: wireText(card.replyText, maxByteCount: TextLimit.reply),
        ]
        // The device requires a non-zero question number; interactions without a question number or prompt description are not sent down, so the device never emits an answer action.
        if let interaction = card.interaction, let field = waitingField(interaction) {
            fields[8] = field
        }
        let unchanged = previous?.fields == fields
        return USBSnapshotTask(
            taskID: TaskCardInteractionIdentifiers.taskID(for: card.id),
            taskVersion: unchanged ? previous!.taskVersion : max(1, (previous?.taskVersion ?? 0) &+ 1),
            fields: fields)
    }

    /// The whole waiting group of field 8: question number, question type, right-swipe meaning, question stem, answer options and optional draft.
    private static func waitingField(_ interaction: TaskCardInteractionSnapshot) -> Data? {
        guard interaction.waitingID != 0 else { return nil }
        let questionType: TaskCardQuestionType
        let rightAction: TaskCardRightAction
        var allowsPrevious = false
        var draft: TaskCardWaitingDraft?
        var options: [TaskCardInteractionOptionSnapshot] = []
        switch interaction.kind {
        case .waiting:
            guard let waiting = interaction.waiting else { return nil }
            questionType = waiting.questionType
            rightAction = waiting.rightAction
            allowsPrevious = waiting.allowsPreviousQuestion
            draft = waiting.draft
            // A navigation item that returns does not occupy an answer bit; the bitmap is computed according to the send order of the remaining options.
            options = interaction.options.filter { $0.kind != .navigationBack }
            precondition(
                questionType == .singleChoice || questionType == .multipleChoice,
                "The question type of a waiting interaction can only be single-choice or multiple-choice")
            precondition(
                (1...maximumAnswerOptions).contains(options.count),
                "A waiting interaction sends 1 to \(maximumAnswerOptions) answer options")
            precondition(rightAction != .openOnMac, "The right swipe of a waiting interaction cannot be open on Mac")
        case .hostHandoff:
            questionType = interaction.waiting?.questionType ?? .openOnMac
            rightAction = .openOnMac
            precondition(
                questionType == .freeText || questionType == .openOnMac,
                "The prompt of an open-on-Mac question is only plain text and open on Mac")
            precondition(
                interaction.waiting?.draft == nil && interaction.waiting?.allowsPreviousQuestion != true,
                "Open on Mac sends no draft and no back bit")
        case .approval:
            return nil
        }
        var data = Data()
        USBHDLCLittleEndian.append(interaction.waitingID, to: &data)
        data.append(questionType.rawValue)
        data.append(rightAction.rawValue | (allowsPrevious ? previousQuestionFlag : 0))
        let question = wireText(interaction.question, maxByteCount: TextLimit.question)
        data.append(UInt8(truncatingIfNeeded: question.count))
        data.append(UInt8(truncatingIfNeeded: question.count >> 8))
        data.append(question)
        data.append(UInt8(options.count))
        for option in options {
            USBHDLCLittleEndian.append(option.id, to: &data)
            data.append(option.kind == .other ? 1 : 0)
            let label = wireText(option.label, maxByteCount: TextLimit.option)
            data.append(UInt8(truncatingIfNeeded: label.count))
            data.append(UInt8(truncatingIfNeeded: label.count >> 8))
            data.append(label)
        }
        if let draft {
            data.append(draftTail(draft, options: options, questionType: questionType))
        }
        return data
    }

    /// The draft tail of field 8: the checked bitmap, the adopted dictation round and the remaining text.
    /// The bitmap is non-zero and only references this question's answers; when Other is selected it carries a non-zero round and valid text, otherwise the round is zero and the text is empty.
    private static func draftTail(
        _ draft: TaskCardWaitingDraft,
        options: [TaskCardInteractionOptionSnapshot],
        questionType: TaskCardQuestionType
    ) -> Data {
        var bitmap: UInt8 = 0
        var otherSelected = false
        for (index, option) in options.enumerated() where draft.selectedOptionIDs.contains(option.id) {
            bitmap |= 1 << UInt8(index)
            if option.kind == .other { otherSelected = true }
        }
        precondition(bitmap != 0, "The draft bitmap is non-zero")
        precondition(
            draft.selectedOptionIDs.allSatisfy { id in options.contains { $0.id == id } },
            "The draft bitmap only references this question's answer options")
        precondition(
            questionType != .singleChoice || bitmap.nonzeroBitCount == 1,
            "A single-choice draft can have only one bit")
        var data = Data([bitmap])
        if otherSelected {
            guard let other = draft.other else {
                preconditionFailure("A draft with Other selected must carry the round and text")
            }
            let text = Data(other.text.replacingOccurrences(of: nul, with: "").utf8)
            precondition(
                (1...maximumDraftTextBytes).contains(text.count),
                "Other draft text is 1 to \(maximumDraftTextBytes) bytes")
            USBHDLCLittleEndian.append(other.round, to: &data)
            data.append(text)
        } else {
            precondition(draft.other == nil, "A draft without Other selected carries no round and text")
            USBHDLCLittleEndian.append(UInt32(0), to: &data)
        }
        return data
    }

    private static func selectedTaskID(board: TaskBoardSnapshot, tasks: [UInt64: USBSnapshotTask]) -> UInt64 {
        if let selectedCardID = board.selectedCardID {
            let taskID = TaskCardInteractionIdentifiers.taskID(for: selectedCardID)
            if tasks[taskID] != nil { return taskID }
        }
        if let card = board.cards.first(where: \.isSelected) {
            let taskID = TaskCardInteractionIdentifiers.taskID(for: card.id)
            if tasks[taskID] != nil { return taskID }
        }
        return 0
    }

    private static func boardFlags(_ board: TaskBoardSnapshot) -> UInt16 {
        var flags: UInt16 = board.isGlobalBrowseMode ? boardFlagGlobalBrowse : 0
        if board.hiddenCount > 0 { flags |= boardFlagHasHidden }
        return flags
    }

    private static func hiddenCount(_ board: TaskBoardSnapshot) -> UInt16 {
        UInt16(clamping: max(0, board.hiddenCount))
    }

    // MARK: - Operations

    /// State content that takes part in comparison and the result digest. The snapshot number and version do not take part.
    fileprivate struct StateContent: Equatable {
        let tasks: [UInt64: USBSnapshotTask]
        let order: [UInt64]
        let selectedTaskID: UInt64
        let boardFlags: UInt16
        let hiddenCount: UInt16
        let tokenMetrics: Data?
    }

    private struct EncodedOperation {
        let operation: USBSnapshotOperation
        let body: Data
    }

    private struct Operations {
        let mode: USBSnapshotTransactionMode
        let list: [EncodedOperation]
    }

    private static func operations(for content: StateContent, previous: StateContent?) -> Operations {
        guard let previous else {
            return Operations(mode: .full, list: fullOperations(content))
        }
        var list: [EncodedOperation] = []
        for taskID in previous.tasks.keys.filter({ content.tasks[$0] == nil }).sorted() {
            list.append(EncodedOperation(operation: .removeTask, body: USBBinaryCodec.uint64(taskID)))
        }
        for taskID in content.tasks.keys.sorted() {
            let task = content.tasks[taskID]!
            guard let old = previous.tasks[taskID] else {
                list.append(EncodedOperation(operation: .addTask, body: record(task)))
                continue
            }
            var body = USBBinaryCodec.uint64(task.taskID)
            body.append(USBBinaryCodec.uint32(task.taskVersion))
            var changed = false
            for fieldID in Set(old.fields.keys).union(task.fields.keys).sorted() {
                let next = task.fields[fieldID]
                guard next != old.fields[fieldID] else { continue }
                changed = true
                // Omitted fields are kept by the device; when field 8 is removed it must be written as zero length to clear it.
                body.append(field(fieldID, next ?? Data()))
            }
            if changed { list.append(EncodedOperation(operation: .updateTask, body: body)) }
        }
        if content.order != previous.order {
            list.append(EncodedOperation(operation: .order, body: orderBody(content.order)))
        }
        if content.selectedTaskID != previous.selectedTaskID {
            list.append(EncodedOperation(
                operation: .selection, body: USBBinaryCodec.uint64(content.selectedTaskID)))
        }
        if content.tokenMetrics != previous.tokenMetrics {
            // When an increment carries no operation 6 the device keeps the original metrics; clearing requires explicitly sending a zero row.
            list.append(EncodedOperation(
                operation: .tokenMetrics, body: content.tokenMetrics ?? Data([0, 0, 0, 0, 0xFF])))
        }
        if content.boardFlags != previous.boardFlags || content.hiddenCount != previous.hiddenCount {
            list.append(EncodedOperation(operation: .boardMetadata, body: boardMetadataBody(content)))
        }
        let mutations = list.filter {
            $0.operation == .addTask || $0.operation == .updateTask || $0.operation == .removeTask
        }.count
        return mutations > USBSnapshotTransaction.maximumMutations
            ? Operations(mode: .full, list: fullOperations(content))
            : Operations(mode: .delta, list: list)
    }

    private static func fullOperations(_ content: StateContent) -> [EncodedOperation] {
        var list = content.tasks.keys.sorted().map {
            EncodedOperation(operation: .addTask, body: record(content.tasks[$0]!))
        }
        list.append(EncodedOperation(operation: .order, body: orderBody(content.order)))
        list.append(EncodedOperation(
            operation: .selection, body: USBBinaryCodec.uint64(content.selectedTaskID)))
        if let tokenMetrics = content.tokenMetrics {
            list.append(EncodedOperation(operation: .tokenMetrics, body: tokenMetrics))
        }
        if content.boardFlags != 0 || content.hiddenCount != 0 {
            list.append(EncodedOperation(operation: .boardMetadata, body: boardMetadataBody(content)))
        }
        return list
    }

    private static func transaction(
        mode: USBSnapshotTransactionMode,
        snapshotNumber: UInt64,
        baseVersion: UInt32,
        targetVersion: UInt32,
        content: StateContent,
        operations: [EncodedOperation]
    ) throws -> USBSnapshotTransaction {
        let digest = digest(of: content)
        var payload = Data(capacity: USBSnapshotTransaction.headerLength + 16 * operations.count)
        payload.append(USBSnapshotTransaction.version)
        payload.append(mode.rawValue)
        USBHDLCLittleEndian.append(snapshotNumber, to: &payload)
        USBHDLCLittleEndian.append(baseVersion, to: &payload)
        USBHDLCLittleEndian.append(targetVersion, to: &payload)
        USBHDLCLittleEndian.append(digest, to: &payload)
        for operation in operations {
            payload.append(operation.operation.rawValue)
            USBHDLCLittleEndian.append(UInt32(operation.body.count), to: &payload)
            payload.append(operation.body)
        }
        USBHDLCLittleEndian.append(CRC32.checksum(payload), to: &payload)
        guard payload.count <= USBSnapshotTransaction.maximumPayloadLength else {
            throw USBSnapshotError.payloadTooLarge(payload.count)
        }
        return USBSnapshotTransaction(
            mode: mode,
            snapshotNumber: snapshotNumber,
            baseVersion: baseVersion,
            targetVersion: targetVersion,
            resultDigest: digest,
            payload: payload,
            resultingState: USBSnapshotState(
                snapshotNumber: snapshotNumber,
                version: targetVersion,
                resultDigest: digest,
                tasks: content.tasks,
                order: content.order,
                selectedTaskID: content.selectedTaskID,
                boardFlags: content.boardFlags,
                hiddenCount: content.hiddenCount,
                tokenMetrics: content.tokenMetrics))
    }

    // MARK: - Digest and encoding

    /// The result digest is over the committed state: each task is written as an operation 1 with all fields, followed by the sorted, selected, non-empty Token metrics,
    /// and dashboard metadata with non-zero values. A full snapshot and an increment that reach the same state produce the same digest.
    /// Firmware: `prepared_digest` in `components/sv_hostlink_tasks/src/task_pool.c`.
    private static func digest(of content: StateContent) -> UInt32 {
        var canonical = Data()
        for taskID in content.tasks.keys.sorted() {
            canonical.append(encoded(.addTask, record(content.tasks[taskID]!)))
        }
        canonical.append(encoded(.order, orderBody(content.order)))
        canonical.append(encoded(.selection, USBBinaryCodec.uint64(content.selectedTaskID)))
        if let tokenMetrics = content.tokenMetrics {
            canonical.append(encoded(.tokenMetrics, tokenMetrics))
        }
        if content.boardFlags != 0 || content.hiddenCount != 0 {
            canonical.append(encoded(.boardMetadata, boardMetadataBody(content)))
        }
        return CRC32.checksum(canonical)
    }

    private static func encoded(_ operation: USBSnapshotOperation, _ body: Data) -> Data {
        var data = Data([operation.rawValue])
        USBHDLCLittleEndian.append(UInt32(body.count), to: &data)
        data.append(body)
        return data
    }

    /// Body of operation 1: task ID, task version, then all fields in increasing field number order.
    private static func record(_ task: USBSnapshotTask) -> Data {
        var data = USBBinaryCodec.uint64(task.taskID)
        data.append(USBBinaryCodec.uint32(task.taskVersion))
        for fieldID in task.fields.keys.sorted() {
            data.append(field(fieldID, task.fields[fieldID]!))
        }
        return data
    }

    private static func field(_ fieldID: UInt8, _ content: Data) -> Data {
        var data = Data([fieldID, UInt8(truncatingIfNeeded: content.count), UInt8(truncatingIfNeeded: content.count >> 8)])
        data.append(content)
        return data
    }

    private static func orderBody(_ order: [UInt64]) -> Data {
        order.reduce(into: Data(capacity: 8 * order.count)) { $0.append(USBBinaryCodec.uint64($1)) }
    }

    private static func boardMetadataBody(_ content: StateContent) -> Data {
        USBBinaryCodec.uint16(content.boardFlags) + USBBinaryCodec.uint16(content.hiddenCount)
    }

    /// Body of operation 6: group flags, row count, selected index, then at most two metric rows. Returns nil when there are no metrics.
    private static func tokenMetrics(_ metrics: TokenMetricsSnapshot) -> Data? {
        let rows = Array(metrics.providers.prefix(2))
        guard !rows.isEmpty else { return nil }
        var flags: UInt16 = 0
        if rows.contains(where: \.isStale) { flags |= 1 << 1 }
        if rows.contains(where: \.usesFallback) { flags |= 1 << 2 }
        if rows.contains(where: { $0.dailyLimit != nil || $0.monthlyLimit != nil }) { flags |= 1 << 3 }
        var data = USBBinaryCodec.uint16(flags)
        data.append(UInt8(rows.count))
        let selectedIndex = metrics.selectedIndex.flatMap { rows.indices.contains($0) ? UInt8($0) : nil }
        data.append(selectedIndex ?? UInt8.max)
        for row in rows {
            let name = wireText(row.name, maxByteCount: TextLimit.tokenName)
            let unit = wireText(row.unit, maxByteCount: TextLimit.tokenUnit)
            let source = wireText(row.dataSource, maxByteCount: TextLimit.tokenSource)
            var rowFlags: UInt8 = 1
            if row.dailyLimit != nil { rowFlags |= 1 << 1 }
            if row.monthlyLimit != nil { rowFlags |= 1 << 2 }
            if row.resetAt != nil { rowFlags |= 1 << 3 }
            if row.windowSeconds != nil { rowFlags |= 1 << 4 }
            if row.usesFallback { rowFlags |= 1 << 5 }
            data.append(1)
            data.append(UInt8(tokenRowFixedLength + name.count + unit.count + source.count))
            data.append(USBBinaryCodec.uint64(row.tokenID))
            data.append(row.showsProviderIcon ? tokenProviderCode(row.provider) : 0)
            data.append(tokenBillingCode(row.billingKind))
            data.append(tokenHealthCode(row.health, isStale: row.isStale))
            data.append(rowFlags)
            data.append(USBBinaryCodec.uint64(milliseconds(row.updatedAt)))
            data.append(USBBinaryCodec.int64(milli(row.collapsedValue)))
            data.append(USBBinaryCodec.int64(milli(row.expandedPrimaryValue)))
            data.append(USBBinaryCodec.int64(milli(row.expandedSecondaryValue)))
            data.append(USBBinaryCodec.int64(milli(row.dailyLimit)))
            data.append(USBBinaryCodec.int64(milli(row.monthlyLimit)))
            data.append(USBBinaryCodec.uint64(milliseconds(row.resetAt)))
            data.append(USBBinaryCodec.uint32(UInt32(clamping: row.windowSeconds ?? 0)))
            data.append(contentsOf: [UInt8(name.count), UInt8(unit.count), UInt8(source.count), 0])
            data.append(name)
            data.append(unit)
            data.append(source)
        }
        return data
    }

    /// Truncates to the byte limit, landing on a complete UTF-8 character. The device rejects text containing NUL, so it is stripped before encoding.
    private static func wireText(_ value: String, maxByteCount: Int) -> Data {
        USBBinaryCodec.variableUTF8(value.replacingOccurrences(of: nul, with: ""), maxByteCount: maxByteCount)
    }

    private static func tokenProviderCode(_ provider: AgentProvider) -> UInt8 {
        switch provider {
        case .claudeCode: 1
        case .codexCLI: 2
        case .geminiCLI: 3
        case .codexApp: 5
        }
    }

    private static func boardStateCode(_ state: BoardState) -> UInt8 {
        switch state {
        case .idle: 0
        case .run: 1
        case .check: 2
        case .input: 3
        case .approve: 4
        case .error: 5
        }
    }

    private static func tokenBillingCode(_ kind: TokenBillingKind) -> UInt8 {
        switch kind {
        case .unknown: 0
        case .usage: 1
        case .fixed: 2
        case .token: 3
        }
    }

    private static func tokenHealthCode(_ health: TokenProviderHealth, isStale: Bool) -> UInt8 {
        if isStale { return 3 }
        return switch health {
        case .unknown: 0
        case .healthy: 1
        case .degraded: 2
        case .error: 4
        }
    }

    private static func milli(_ value: Double?) -> Int64 {
        guard let value, value.isFinite else { return 0 }
        let scaled = value * 1_000
        if scaled >= Double(Int64.max) { return Int64.max }
        if scaled <= Double(Int64.min) { return Int64.min }
        return Int64(scaled.rounded())
    }

    private static func milliseconds(_ date: Date?) -> UInt64 {
        guard let date else { return 0 }
        return UInt64(max(0, date.timeIntervalSince1970 * 1_000))
    }
}

extension USBSnapshotState {
    fileprivate var content: USBSnapshotCodec.StateContent {
        USBSnapshotCodec.StateContent(
            tasks: tasks,
            order: order,
            selectedTaskID: selectedTaskID,
            boardFlags: boardFlags,
            hiddenCount: hiddenCount,
            tokenMetrics: tokenMetrics)
    }
}
