struct ScreenFirmwareSemanticVersion: Comparable, Sendable {
    let major: UInt64
    let minor: UInt64
    let patch: UInt64

    init?(_ rawValue: String) {
        let components = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3 else { return nil }

        var values: [UInt64] = []
        values.reserveCapacity(3)
        for component in components {
            guard !component.isEmpty,
                  component.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let value = UInt64(component) else {
                return nil
            }
            values.append(value)
        }

        major = values[0]
        minor = values[1]
        patch = values[2]
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}
