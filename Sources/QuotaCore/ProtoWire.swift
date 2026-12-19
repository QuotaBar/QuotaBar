import Foundation

/// Just enough of the protobuf wire format to pull numbers and nested
/// messages out of a blob whose schema is not published.
///
/// Fields are read by number; anything malformed makes the whole message
/// read as empty rather than throwing, so a format change degrades to "no
/// data" instead of to wrong data.
struct ProtoMessage {
    private(set) var varints: [Int: [UInt64]] = [:]
    private(set) var bytes: [Int: [Data]] = [:]

    init(_ data: Data) {
        guard let parsed = Self.parse(data) else { return }
        self = parsed
    }

    private init() {}

    func int(_ field: Int) -> Int? {
        varints[field]?.first.flatMap { Int(exactly: $0) }
    }

    func message(_ field: Int) -> ProtoMessage? {
        bytes[field]?.first.map(ProtoMessage.init)
    }

    func string(_ field: Int) -> String? {
        bytes[field]?.first.flatMap { String(data: $0, encoding: .utf8) }
    }

    var isEmpty: Bool { varints.isEmpty && bytes.isEmpty }

    private static func parse(_ data: Data) -> ProtoMessage? {
        var out = ProtoMessage()
        let raw = [UInt8](data)
        var index = 0
        func varint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while index < raw.count, shift < 64 {
                let byte = raw[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
            return nil
        }
        while index < raw.count {
            guard let key = varint() else { return nil }
            let field = Int(key >> 3)
            guard field > 0 else { return nil }
            switch key & 7 {
            case 0:
                guard let value = varint() else { return nil }
                out.varints[field, default: []].append(value)
            case 1:
                guard index + 8 <= raw.count else { return nil }
                index += 8
            case 2:
                guard let length = varint(), length <= UInt64(raw.count - index) else { return nil }
                let end = index + Int(length)
                out.bytes[field, default: []].append(Data(raw[index..<end]))
                index = end
            case 5:
                guard index + 4 <= raw.count else { return nil }
                index += 4
            default:
                return nil
            }
        }
        return out
    }
}
