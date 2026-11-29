import Foundation

/// Splits one snapshot transaction into address 1 `0x18` fragments. A fragment body has no type number; the transport layer adds it when writing out.
/// Firmware: `components/sv_hostlink/src/messages/snapshot/reassemble.c`.
public enum USBSnapshotFragmenter {
    /// Snapshot number, fragment index, fragment count and total length.
    public static let headerLength = 16
    /// Number of snapshot bytes carried by a non-final fragment; the final fragment uses its actual length.
    public static let dataLength = 256

    public static func makeFrames(for transaction: USBSnapshotTransaction) -> [ScreenPacketFrame] {
        let payload = transaction.payload
        let count = max(1, (payload.count + dataLength - 1) / dataLength)
        return (0..<count).map { index in
            let start = index * dataLength
            let end = min(start + dataLength, payload.count)
            var body = Data(capacity: headerLength + end - start)
            USBHDLCLittleEndian.append(transaction.snapshotNumber, to: &body)
            body.append(UInt8(truncatingIfNeeded: index))
            body.append(UInt8(truncatingIfNeeded: index >> 8))
            body.append(UInt8(truncatingIfNeeded: count))
            body.append(UInt8(truncatingIfNeeded: count >> 8))
            USBHDLCLittleEndian.append(UInt32(payload.count), to: &body)
            body.append(payload.subdata(in: start..<end))
            return ScreenPacketFrame(
                kind: .displaySnapshotFrame,
                sequence: transaction.snapshotNumber,
                chunkIndex: index,
                chunkCount: count,
                payload: body)
        }
    }
}
