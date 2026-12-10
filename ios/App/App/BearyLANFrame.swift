import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：帧编解码（帧／帧类型／编码器／增量解码器）（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Frames (length-prefixed, incremental decoder)
//
// Wire format (all integers big-endian):
//   [UInt32 totalLength][UInt8 kind][payload]
//   kind 0 (JSON):  payload is a JSON document (a BearyLANMessage).
//   kind 1 (media): [UInt32 headerLength][header JSON][raw media bytes]
//   totalLength covers everything after itself.
// The decoder is incremental: feed it whatever the socket delivered and it
// returns every complete frame, keeping a partial tail for next time.

enum BearyLANFrame {
    case json(Data)
    case mediaPart(header: Data, bytes: Data)
}

enum BearyLANFrameKind: UInt8 {
    case json = 0
    case mediaPart = 1
}

enum BearyLANFrameCodec {

    static func encode(_ frame: BearyLANFrame) -> Data {
        var out = Data()
        switch frame {
        case .json(let json):
            var total = UInt32(json.count + 1).bigEndian
            out.append(Data(bytes: &total, count: MemoryLayout<UInt32>.size))
            out.append(BearyLANFrameKind.json.rawValue)
            out.append(json)
        case .mediaPart(let header, let bytes):
            let totalLength = 1 + MemoryLayout<UInt32>.size + header.count + bytes.count
            var total = UInt32(totalLength).bigEndian
            var headerLength = UInt32(header.count).bigEndian
            out.append(Data(bytes: &total, count: MemoryLayout<UInt32>.size))
            out.append(BearyLANFrameKind.mediaPart.rawValue)
            out.append(Data(bytes: &headerLength, count: MemoryLayout<UInt32>.size))
            out.append(header)
            out.append(bytes)
        }
        return out
    }
}

struct BearyLANFrameDecoder {
    private var buffer = Data()
    /// Set when a frame claims a length past the cap (peer misbehaving or
    /// out of sync); the caller should drop the connection.
    private(set) var isCorrupt = false

    mutating func append(_ data: Data) -> [BearyLANFrame] {
        buffer.append(data)
        var frames: [BearyLANFrame] = []
        while !isCorrupt {
            guard buffer.count >= MemoryLayout<UInt32>.size else { break }
            let totalLength = Int(buffer.prefix(MemoryLayout<UInt32>.size).withUnsafeBytes {
                $0.load(as: UInt32.self).bigEndian
            })
            guard totalLength >= 1, totalLength <= BearyLANConstants.maxFrameBytes else {
                isCorrupt = true
                buffer.removeAll()
                break
            }
            let frameTotal = MemoryLayout<UInt32>.size + totalLength
            guard buffer.count >= frameTotal else { break }
            let body = buffer.subdata(in: MemoryLayout<UInt32>.size..<frameTotal)
            buffer.removeSubrange(0..<frameTotal)
            guard let kindByte = body.first,
                  let kind = BearyLANFrameKind(rawValue: kindByte) else {
                isCorrupt = true
                break
            }
            switch kind {
            case .json:
                frames.append(.json(Data(body.dropFirst())))
            case .mediaPart:
                let headerStart = 1
                guard body.count >= headerStart + MemoryLayout<UInt32>.size else {
                    isCorrupt = true
                    break
                }
                let headerLength = Int(body.subdata(in: headerStart..<(headerStart + MemoryLayout<UInt32>.size)).withUnsafeBytes {
                    $0.load(as: UInt32.self).bigEndian
                })
                let headerEnd = headerStart + MemoryLayout<UInt32>.size + headerLength
                guard headerLength >= 0, body.count >= headerEnd else {
                    isCorrupt = true
                    break
                }
                let header = Data(body[(headerStart + MemoryLayout<UInt32>.size)..<headerEnd])
                let bytes = Data(body[headerEnd...])
                frames.append(.mediaPart(header: header, bytes: bytes))
            }
        }
        return frames
    }
}
