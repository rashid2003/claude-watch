import Foundation
import Compression

// Frames on the wire. Every frame is a JSON object. Small frames go as WebSocket text frames; a frame whose JSON is
// at least `LiveCodec.compressMinBytes` goes as a binary frame `0x01` + raw deflate of that JSON, when the phone
// advertised `"z"` (`LiveCaps.zlib`) and compression actually saves bytes. Apple's Compression framework (raw deflate, RFC 1951; `COMPRESSION_ZLIB`)
// is on macOS and iOS alike: no dependency.

/// One WebSocket message.
public enum LiveWire: Hashable, Sendable {
    case text(String)
    case binary(Data)

    public var byteCount: Int {
        switch self { case .text(let s): s.utf8.count; case .binary(let d): d.count }
    }
}

public enum LiveCodecError: Error, Equatable {
    /// A binary frame that doesn't start with a known marker.
    case unknownBinaryMarker(UInt8?)
    /// A compressed body that doesn't inflate, or inflates past the limit.
    case badCompressedBody
}

public enum LiveCodec {
    /// Frames this big or bigger are compressed (when the peer takes it).
    public static let compressMinBytes = 2048
    /// First byte of a binary frame holding raw-deflated JSON.
    public static let deflateMarker: UInt8 = 0x01
    /// Largest JSON a compressed frame may inflate to (the relay caps frames at 1 MB; snapshots inflate ~6×).
    public static let maxInflatedBytes = 16 << 20

    /// The frame's JSON (sorted keys, dates as seconds since 1970).
    public static func data(_ frame: LiveFrame) throws -> Data { try WireCoder.encoder.encode(frame) }

    /// The WebSocket message for a frame. `compress`: the peer advertised `"z"`.
    public static func encode(_ frame: LiveFrame, compress: Bool) throws -> LiveWire {
        wire(for: try data(frame), compress: compress)
    }

    /// The WebSocket message for already-encoded frame JSON (e.g. a `d` frame encoded once for many sockets).
    public static func wire(for json: Data, compress: Bool) -> LiveWire {
        if compress, json.count >= compressMinBytes, let z = LiveCompression.deflate(json), z.count + 1 < json.count {
            var out = Data(capacity: z.count + 1)
            out.append(deflateMarker)
            out.append(z)
            return .binary(out)
        }
        return .text(String(decoding: json, as: UTF8.self))
    }

    public static func decode(_ wire: LiveWire) throws -> LiveFrame {
        switch wire {
        case .text(let s): return try decode(json: Data(s.utf8))
        case .binary(let d): return try decode(binary: d)
        }
    }

    public static func decode(json: Data) throws -> LiveFrame {
        try WireCoder.decoder.decode(LiveFrame.self, from: json)
    }

    public static func decode(binary d: Data) throws -> LiveFrame {
        guard let first = d.first, first == deflateMarker else { throw LiveCodecError.unknownBinaryMarker(d.first) }
        guard let json = LiveCompression.inflate(d.dropFirst(), maxBytes: maxInflatedBytes) else {
            throw LiveCodecError.badCompressedBody
        }
        return try decode(json: json)
    }
}

/// Raw deflate (zlib's format without header, RFC 1951) through Apple's Compression framework.
public enum LiveCompression {
    public static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        return try? (data as NSData).compressed(using: .zlib) as Data
    }

    /// Nil when the bytes aren't valid deflate or inflate to more than `maxBytes`. Streams, so a hostile body
    /// can't make it allocate past the limit.
    public static func inflate(_ data: Data, maxBytes: Int = LiveCodec.maxInflatedBytes) -> Data? {
        guard !data.isEmpty else { return nil }
        let src = [UInt8](data)
        let chunk = 64 << 10
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(streamPtr) }
        var out = Data()
        return src.withUnsafeBufferPointer { (buf: UnsafeBufferPointer<UInt8>) -> Data? in
            streamPtr.pointee.src_ptr = buf.baseAddress!
            streamPtr.pointee.src_size = buf.count
            while true {
                streamPtr.pointee.dst_ptr = dst
                streamPtr.pointee.dst_size = chunk
                let status = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - streamPtr.pointee.dst_size
                if produced > 0 {
                    guard out.count + produced <= maxBytes else { return nil }
                    out.append(dst, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_END: return out.isEmpty ? nil : out
                case COMPRESSION_STATUS_OK:
                    // No progress with input left and room to write: truncated / corrupt.
                    if produced == 0 && streamPtr.pointee.src_size == 0 { return nil }
                default: return nil
                }
            }
        }
    }
}
