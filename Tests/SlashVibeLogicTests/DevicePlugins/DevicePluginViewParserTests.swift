import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Decoding of the component-tree device UI (plugin-link-v1"Component-tree device UI" component catalog).
@Suite
struct DevicePluginViewParserTests {
    private func json(_ text: String) throws -> PluginLinkJSON {
        try JSONDecoder().decode(PluginLinkJSON.self, from: Data(text.utf8))
    }

    @Test
    func stackWithListAndHintsDecodes() throws {
        let tree = try json(#"""
        {"type":"stack","children":[
          {"type":"text","text":"To-do","style":"title"},
          {"type":"list","items":[{"title":"A","caption":"c","tone":"accent"},{"title":"B"}],"selected":1},
          {"type":"stat","value":3,"label":"open"},
          {"type":"hints","items":[{"key":"KEY1","label":"Add"}]}
        ]}
        """#)
        let view = try DevicePluginViewParser.view(from: tree)
        #expect(view == .stack(axis: .vertical, spacing: 12, children: [
            .text("To-do", style: .title, tone: .normal),
            .list(items: [.init(title: "A", caption: "c", tone: .accent), .init(title: "B", caption: nil, tone: .normal)],
                  selected: 1),
            .stat(value: "3", label: "open"),
            .hints([.init(key: "KEY1", label: "Add")]),
        ]))
    }

    @Test(arguments: [
        #"{"type":"chart"}"#,
        #"{"text":"no type"}"#,
        #"{"type":"image","path":"../secret.png"}"#,
        #"{"type":"stack","children":[{"type":"text"},{"type":"video"}]}"#,
    ])
    func unknownOrEscapingNodesRejectTheWholeTree(text: String) throws {
        #expect(throws: DevicePluginViewParser.TreeError.self) {
            try DevicePluginViewParser.view(from: try json(text))
        }
    }

    @Test
    func numbersOutsideTheIntegerRangeDoNotCrash() throws {
        let stat = try DevicePluginViewParser.view(from: try json(#"{"type":"stat","value":1e300}"#))
        #expect(stat == .stat(value: String(1e300), label: ""))
        let fractional = try DevicePluginViewParser.view(from: try json(#"{"type":"stat","value":2.5}"#))
        #expect(fractional == .stat(value: "2.5", label: ""))
        for selected in ["1e30", "-1e30", "1.5"] {
            let list = try DevicePluginViewParser.view(from: try json(#"{"type":"list","items":[],"selected":"# + selected + "}"))
            #expect(list == .list(items: [], selected: nil))
        }
    }

    @Test
    func spacingIsClampedToTheAllowedRange() throws {
        let wide = try DevicePluginViewParser.view(from: try json(#"{"type":"stack","spacing":1e9}"#))
        #expect(wide == .stack(axis: .vertical, spacing: 200, children: []))
        let negative = try DevicePluginViewParser.view(from: try json(#"{"type":"stack","spacing":-5}"#))
        #expect(negative == .stack(axis: .vertical, spacing: 0, children: []))
    }

    @Test
    func treesBeyondTheLimitsAreRejected() throws {
        let manyNodes = "[" + Array(repeating: #"{"type":"text","text":"x"}"#, count: 200).joined(separator: ",") + "]"
        let longList = "[" + Array(repeating: #"{"title":"x"}"#, count: 51).joined(separator: ",") + "]"
        let longText = String(repeating: "\u{5B57}", count: 501)  // one Chinese character ("character") repeated 501 times
        for text in [
            #"{"type":"stack","children":"# + manyNodes + "}",
            #"{"type":"list","items":"# + longList + "}",
            #"{"type":"text","text":""# + longText + #""}"#,
        ] {
            #expect(throws: DevicePluginViewParser.TreeError.self) {
                try DevicePluginViewParser.view(from: try json(text))
            }
        }
        let atLimit = "[" + Array(repeating: #"{"type":"text","text":"x"}"#, count: 199).joined(separator: ",") + "]"
        _ = try DevicePluginViewParser.view(from: try json(#"{"type":"stack","children":"# + atLimit + "}"))
    }

    @Test
    func pageDataRoundTripsThroughPluginValue() throws {
        let data = try json(#"{"a":[1,true,null,"x"],"b":{"c":2.5}}"#)
        #expect(DevicePluginViewParser.json(from: DevicePluginViewParser.value(from: data)) == data)
    }
}
