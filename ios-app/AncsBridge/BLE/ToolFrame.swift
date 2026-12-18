import Foundation

struct ToolFrame: Equatable {
    let op: UInt8
    let id: UInt32
    let payload: [UInt8]

    var data: Data {
        var value = id.littleEndian
        return Data([1, op] + withUnsafeBytes(of: &value) { Array($0) } + payload)
    }

    static func decode(_ data: Data) -> Self? {
        guard (6...20).contains(data.count), data.first == 1 else { return nil }
        let bytes = Array(data)
        let id = bytes[2..<6].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let payload = Array(bytes.dropFirst(6))
        guard id != 0 else { return nil }
        switch bytes[1] {
        case 1, 5, 6, 7, 8, 10, 20, 21, 126: guard payload.isEmpty else { return nil }
        case 2: guard payload.count == 1, payload[0] <= 31 else { return nil }
        case 3: guard payload.count == 1, payload[0] <= 4 else { return nil }
        case 4: guard payload.count == 2, [0, 3, 10].contains(payload[0]), [1, 3].contains(payload[1]) else { return nil }
        case 9: guard (3...14).contains(payload.count), payload[0] < payload[1], payload[1] <= 16 else { return nil }
        case 16:
            guard payload.count == 3, payload[0] <= 31, (1...5).contains(payload[1]),
                  (1...payload[1]).contains(payload[2]) else { return nil }
        case 17: guard payload.count == 1, payload[0] <= 10 else { return nil }
        case 18: guard payload.count == 1, (1...5).contains(payload[0]) else { return nil }
        case 19: guard payload.count == 1, payload[0] <= 1 else { return nil }
        default: return nil
        }
        return Self(op: bytes[1], id: id, payload: payload)
    }
}

/// One encrypted subscription. Reserve each command before dispatch, even while
/// the camera is busy. Results refer to the phone's independent request IDs.
struct ToolSession {
    private var lastCommand: UInt32 = 0

    mutating func accept(_ frame: ToolFrame) -> Bool {
        if lastCommand == 0 {
            guard frame.op == 1 else { return false }
        } else {
            if frame.op == 3 { return true }
            guard (4...8).contains(frame.op) || (18...21).contains(frame.op), frame.id > lastCommand else { return false }
        }
        lastCommand = frame.id
        return true
    }
}
