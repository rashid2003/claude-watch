import Foundation
import WatchProtocol

/// One `/v1/live` WebSocket (wire protocol 5). Frames are decoded here, off the main actor (a compressed `snap` is
/// inflated and parsed before `MacLink` sees it); only the apply step runs on the main actor.
final class LiveSocket: LiveTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var _lastBytes = 0

    init(task: URLSessionWebSocketTask) {
        self.task = task
        task.maximumMessageSize = 16 << 20
        task.resume()
    }

    var lastBytes: Int { lock.withLock { _lastBytes } }

    func send(_ frame: LiveFrame) async throws {
        // The phone's frames are all small: text, never compressed.
        let data = try LiveCodec.data(frame)
        do { try await task.send(.string(String(decoding: data, as: UTF8.self))) } catch { throw mapped(error) }
    }

    func receive() async throws -> LiveFrame {
        while true {
            let msg: URLSessionWebSocketTask.Message
            do { msg = try await task.receive() } catch { throw mapped(error) }
            let wire: LiveWire
            switch msg {
            case .string(let s): wire = .text(s)
            case .data(let d): wire = .binary(d)
            @unknown default: continue
            }
            lock.withLock { _lastBytes = wire.byteCount }
            // A frame this build can't read is skipped rather than dropping the socket; a skipped `d` frame shows
            // up as a gap at the next one and is resynced.
            if let f = try? LiveCodec.decode(wire) { return f }
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }

    var closeInfo: String? {
        guard task.closeCode != .invalid else { return nil }
        let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return "closed \(task.closeCode.rawValue)" + (reason.isEmpty ? "" : " · \(reason)")
    }

    /// The upgrade's HTTP answer decides: 401 the Mac forgot this phone, 404 a Mac without `/v1/live`.
    private func mapped(_ error: Error) -> Error {
        if error is CancellationError { return error }
        switch (task.response as? HTTPURLResponse)?.statusCode {
        case 401: return RemoteError.unauthorized
        case 404: return LiveError.notSupported
        default: return RemoteError.unreachable(closeInfo ?? error.localizedDescription)
        }
    }
}
