import Foundation
import Testing

struct ArchitectureGuardTests {
    enum Module: String, CaseIterable {
        case app = "LuthierApp"
        case keyboard = "KeyboardKit"
        case remap = "MacRemap"
        case transport = "HIDTransport"
        case lighting = "LightingEngine"
        case registry = "DriverRegistry"
        case kbctl
        case oled = "OledStudio"
        case state = "StateStore"

        var forbidden: [String] {
            // Match RogDevice and isROG without treating "progress" as a brand.
            let brand = #"(?i:azoth|asus|vgn|v98|0x0b05|1cef|1ace|(?<![a-z])rog)|Rog|ROG"#
            let wireLiteral = #"(?i:0x[0-9a-f]+)"#
            let driverLiteral = #""(?:[a-zA-Z0-9_-]+\.)+v\d+""#
            let fixedIdentity = #"(?i)\b(?:driver|driverID|vid|pid|vendorID|productID)\s*(?:==|!=|=|:)\s*["0-9]"#
            switch self {
            case .app:
                return [brand, wireLiteral]
            case .keyboard:
                return [brand, driverLiteral]
            case .remap:
                return [brand]
            case .transport:
                return [brand, #"(?i:0xff\s*,\s*0xaa\b)"#]
            case .lighting:
                return [brand, #"\.seconds\s*\(\s*4\s*\)"#]
            case .registry:
                // A new vendor must not introduce a type-specific route either.
                // The system keyboard is the non-plugin fallback.
                return [brand, driverLiteral, fixedIdentity,
                        #"\bdriver\s*(?:==|!=)\s*(?!GenericMacDevice\b)[A-Z]\w*\.driverID\b"#]
            case .kbctl:
                return [
                    #"\bimport\s+(?:DriverASUSRog|DriverVgn)\b"#,
                    #"\[\s*1_?000\s*,\s*2_?000\s*,\s*4_?000\s*,\s*8_?000\s*,?\s*\]"#,
                ]
            case .oled:
                return [brand, #"\b(?:184|97)\b"#]
            case .state:
                return [brand, wireLiteral, driverLiteral, fixedIdentity, #"\bimport\s+Driver\w+"#]
            }
        }
    }

    @Test(arguments: Module.allCases)
    func sharedSourcesRespectDriverBoundaries(module: Module) throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = project.appendingPathComponent("Sources/\(module.rawValue)")
        let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        try #require(!files.isEmpty, "Missing Swift sources in \(directory.path)")
        let rules = try module.forbidden.map { try NSRegularExpression(pattern: $0) }

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let fullRange = NSRange(source.startIndex..., in: source)
            let allowed = module == .registry ? try pluginDeclarations(in: source) : []
            for rule in rules {
                for match in rule.matches(in: source, range: fullRange) {
                    if allowed.contains(where: { $0.contains(match.range.location) }) { continue }
                    let range = try #require(Range(match.range, in: source))
                    let line = source[..<range.lowerBound].count(where: \.isNewline) + 1
                    let path = file.path.dropFirst(project.path.count + 1)
                    Issue.record("\(path):\(line) contains driver-specific '\(source[range])'")
                }
            }
        }
    }

    // Only concrete plugin imports, top-level adapters and the default plugin list may name vendors.
    private func pluginDeclarations(in source: String) throws -> [NSRange] {
        let patterns = [
            #"(?m)^import (?:DriverASUSRog|DriverVgn)$"#,
            #"(?ms)^(?:public struct RogDriverPlugin|extension VgnDriverPlugin): KeyboardDriverPlugin \{.*?^\}"#,
            #"plugins:\s*\[any KeyboardDriverPlugin\]\s*=\s*\[\s*(?:\w+DriverPlugin\(\)\s*,\s*)*\w+DriverPlugin\(\)\s*,?\s*\]"#,
        ]
        return try patterns.flatMap {
            try NSRegularExpression(pattern: $0).matches(in: source, range: NSRange(source.startIndex..., in: source)).map(\.range)
        }
    }
}
