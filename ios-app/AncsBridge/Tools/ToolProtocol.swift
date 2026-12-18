import Foundation

/// Companion tools v1 opcodes. See docs/companion-protocol.md.
enum ToolOp: UInt8 {
    case hello = 1
    case state = 2
    case result = 3
    case capture = 4
    case flip = 5
    case cancel = 6
    case ring = 7
    case stop = 8
    case contact = 9
    case clear = 10
    case cameraState = 16
    case countdown = 17
    case zoom = 18
    case flash = 19
    case videoStart = 20
    case videoStop = 21
}

/// Optional camera extensions have their own state frame so v1 watches can
/// continue decoding the original five-bit trust and permission mask.
struct CameraStateMask: OptionSet {
    let rawValue: UInt8
    static let videoArmed = CameraStateMask(rawValue: 1)
    static let recording = CameraStateMask(rawValue: 2)
    static let flashSupported = CameraStateMask(rawValue: 4)
    static let flashOn = CameraStateMask(rawValue: 8)
    static let busy = CameraStateMask(rawValue: 16)
}

/// RESULT payload byte.
enum ToolResultCode: UInt8 {
    case completed = 0
    case denied = 1
    case unavailable = 2
    case failed = 3
    case cancelled = 4
}

/// STATE payload mask.
struct ToolStateMask: OptionSet {
    let rawValue: UInt8

    static let trusted = ToolStateMask(rawValue: 1)
    static let cameraAllowed = ToolStateMask(rawValue: 2)
    static let cameraReady = ToolStateMask(rawValue: 4)
    static let ringAllowed = ToolStateMask(rawValue: 8)
    static let contactsAllowed = ToolStateMask(rawValue: 16)
}

/// CAPTURE payload: delay seconds (0, 3, 10) and count (1, 3).
enum ToolCaptureRequest {
    static let allowedDelays: Set<UInt8> = [0, 3, 10]
    static let allowedCounts: Set<UInt8> = [1, 3]

    static func parse(_ payload: [UInt8]) -> (delay: Int, count: Int)? {
        guard payload.count == 2,
              allowedDelays.contains(payload[0]),
              allowedCounts.contains(payload[1]) else { return nil }
        return (Int(payload[0]), Int(payload[1]))
    }
}

/// Human-checkable trust code derived from the HELLO ID, shown on both devices.
enum ToolConfirmationCode {
    static func make(_ helloID: UInt32) -> String {
        String(helloID)
    }
}

/// Builds CONTACT transfers. Each chunk payload is [index, total, 1...12 bytes],
/// where the bytes are UTF-8 name, NUL, UTF-8 number.
enum ToolContactChunker {
    static let maxChunkBytes = 12
    static let maxChunks = 16

    /// Returns nil when fields are empty, contain NUL, or exceed 16 chunks.
    static func frames(name: String, number: String, id: UInt32) -> [ToolFrame]? {
        guard !name.isEmpty, !number.isEmpty,
              !name.contains("\0"), !number.contains("\0") else { return nil }

        var bytes = Array(name.utf8)
        bytes.append(0)
        bytes.append(contentsOf: Array(number.utf8))

        let count = (bytes.count + maxChunkBytes - 1) / maxChunkBytes
        guard count >= 1, count <= maxChunks else { return nil }

        return (0..<count).map { index in
            let start = index * maxChunkBytes
            let end = min(start + maxChunkBytes, bytes.count)
            let chunk: [UInt8] = Array(bytes[start..<end])
            return ToolFrame(op: ToolOp.contact.rawValue,
                             id: id,
                             payload: [UInt8(index), UInt8(count)] + chunk)
        }
    }
}
