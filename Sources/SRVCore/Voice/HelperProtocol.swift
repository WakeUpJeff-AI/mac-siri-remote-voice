//
//  HelperProtocol.swift
//
//  Wire format between the root capture helper (srv-helper) and the menu bar app.
//  Every message is [type u8][length u16 LE][payload]. The app never sends anything the
//  helper parses; a connected client simply means "capture is wanted".
//
import Foundation

enum HelperProtocol {
    static let version = 1
    static let socketPath = "/var/run/mac-siri-remote-voice.sock"
    static let maxPayload = 0xFFFF

    enum MessageType: UInt8 {
        case hello = 0x00
        case voiceFrame = 0x01
        case status = 0x02
    }

    enum Message: Equatable {
        case hello(version: Int)
        case voiceFrame(sequence: UInt16, attributeHandle: UInt16, opus: Data)
        case status(state: String, detail: String)
    }

    // MARK: Encoding (helper side)

    static func encode(_ message: Message) -> Data {
        let type: MessageType
        var payload = Data()
        switch message {
        case .hello(let version):
            type = .hello
            payload = json(["version": version])
        case .voiceFrame(let sequence, let attributeHandle, let opus):
            type = .voiceFrame
            payload.append(contentsOf: le16(sequence) + le16(attributeHandle))
            payload.append(opus)
        case .status(let state, let detail):
            type = .status
            payload = json(["state": state, "detail": String(detail.prefix(500))])
        }
        precondition(payload.count <= maxPayload)
        var out = Data([type.rawValue])
        out.append(contentsOf: le16(UInt16(payload.count)))
        out.append(payload)
        return out
    }

    static func encode(frame: RemoteVoiceFrame) -> Data {
        encode(.voiceFrame(sequence: frame.sequence, attributeHandle: frame.attributeHandle,
                           opus: frame.opusPayload))
    }

    private static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    // MARK: Decoding (app side)

    /// Incremental decoder: feed raw socket bytes, get complete messages. Unknown message types
    /// are skipped (forward compatible); malformed payloads are dropped, never trusted.
    final class Decoder {
        private var buffer = [UInt8]()

        func feed(_ data: Data) -> [Message] {
            buffer.append(contentsOf: data)
            var messages: [Message] = []
            var offset = 0
            while buffer.count - offset >= 3 {
                let length = Int(buffer[offset + 1]) | (Int(buffer[offset + 2]) << 8)
                guard buffer.count - offset - 3 >= length else { break }
                let typeByte = buffer[offset]
                let payload = Array(buffer[(offset + 3)..<(offset + 3 + length)])
                offset += 3 + length
                if let type = MessageType(rawValue: typeByte),
                   let message = Self.decode(type: type, payload: payload) {
                    messages.append(message)
                }
            }
            if offset > 0 { buffer.removeFirst(offset) }
            return messages
        }

        private static func decode(type: MessageType, payload: [UInt8]) -> Message? {
            switch type {
            case .hello:
                let object = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                return .hello(version: object?["version"] as? Int ?? 0)
            case .voiceFrame:
                guard payload.count >= 6 else { return nil }
                let sequence = UInt16(payload[0]) | (UInt16(payload[1]) << 8)
                let handle = UInt16(payload[2]) | (UInt16(payload[3]) << 8)
                return .voiceFrame(sequence: sequence, attributeHandle: handle,
                                   opus: Data(payload[4...]))
            case .status:
                let object = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                return .status(state: object?["state"] as? String ?? "unknown",
                               detail: object?["detail"] as? String ?? "")
            }
        }
    }
}
