import Foundation

public enum TXShippingResponseParser {
    public static func parse(_ line: String) throws -> TXShippingStatus {
        guard line.hasPrefix("SVDBG:TXUSB SHIP_STATUS "),
              let fields = ScreenDebugLineParser.keyValueFields(in: line),
              let pending = flag(fields["pending"]), let confirmed = flag(fields["confirmed"]),
              let operation = fields["op"].flatMap(UInt8.init), operation <= 2,
              let outcome = fields["outcome"].flatMap(UInt8.init), outcome <= 6,
              let state = fields["state"].flatMap(UInt8.init), state <= 2 || state == 255,
              let result = fields["result"].flatMap(UInt8.init), result <= 4 || result == 255,
              let guarded = flag(fields["guarded"]),
              let generation = fields["generation"].flatMap(UInt32.init),
              !confirmed || (!pending && outcome == 3 && state <= 2 && result == 0),
              pending == (outcome == 1 || outcome == 2) else { throw TXShippingError.invalidResponse }
        return .init(pending: pending, confirmed: confirmed, operation: operation, outcome: outcome,
                     state: state, result: result, guarded: guarded, generation: generation)
    }

    private static func flag(_ value: String?) -> Bool? {
        switch value { case "0": false; case "1": true; default: nil }
    }
}
