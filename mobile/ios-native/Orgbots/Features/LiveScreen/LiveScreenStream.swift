import Foundation
import UIKit

/// One connection to the server's live stream: a `multipart/x-mixed-replace` response of
/// JPEG parts, each with its `Content-Length`. URLSession splits such a response itself —
/// a new response for each part, and only the part's bytes, headers gone — so a part is
/// a frame when it is a whole JPEG, or when the next part begins; the headered form is
/// read too, should the bytes ever come through whole. Parsed and decoded off the main thread as
/// the bytes land; when several frames arrive at once only the newest is decoded, so the
/// picture keeps up rather than queueing.
nonisolated final class LiveMJPEGConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "orgbots.live-screen"
        return q
    }()

    private var session: URLSession?
    private var buffer = Data()
    private var finished: CheckedContinuation<Void, Never>?
    private let onFrame: @Sendable (UIImage) -> Void
    private var ok = false

    private static let headerEnd = Data("\r\n\r\n".utf8)

    init(onFrame: @escaping @Sendable (UIImage) -> Void) {
        self.onFrame = onFrame
    }

    /// Runs until the stream ends, fails, or the task is cancelled.
    func run(_ request: URLRequest) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                queue.addOperation {
                    self.finished = c
                    let config = URLSessionConfiguration.default
                    config.httpShouldSetCookies = false
                    config.httpCookieAcceptPolicy = .never
                    config.timeoutIntervalForRequest = 20
                    config.timeoutIntervalForResource = 24 * 3600
                    config.requestCachePolicy = .reloadIgnoringLocalCacheData
                    let session = URLSession(configuration: config, delegate: self, delegateQueue: self.queue)
                    self.session = session
                    session.dataTask(with: request).resume()
                }
            }
        } onCancel: {
            queue.addOperation { self.session?.invalidateAndCancel() }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void)
    {
        if ok {
            // The next part: whatever the last one held is its frame.
            frame(buffer)
            buffer = Data()
            completionHandler(.allow)
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        ok = status == 200
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        // A bare JPEG (the part, as URLSession hands it over): a frame once it ends.
        if buffer.starts(with: Self.jpegStart) {
            if Self.endsJPEG(buffer) {
                frame(buffer)
                buffer = Data()
            }
            return
        }
        var newest: Data?
        while true {
            guard let head = buffer.range(of: Self.headerEnd) else { break }
            let header = String(decoding: buffer[buffer.startIndex..<head.lowerBound], as: UTF8.self)
            guard let length = Self.contentLength(header) else {
                buffer.removeSubrange(buffer.startIndex..<head.upperBound)
                continue
            }
            let start = head.upperBound
            guard buffer.distance(from: start, to: buffer.endIndex) >= length else { break }
            let end = buffer.index(start, offsetBy: length)
            newest = buffer.subdata(in: start..<end)
            buffer.removeSubrange(buffer.startIndex..<end)
        }
        // Keep the buffer's indices from creeping: start it over from zero.
        buffer = Data(buffer)
        if let newest { frame(newest) }
    }

    /// A frame that won't decode is skipped; the next replaces it.
    private func frame(_ jpeg: Data) {
        guard jpeg.starts(with: Self.jpegStart),
              let image = UIImage(data: jpeg)?.preparingForDisplay() ?? UIImage(data: jpeg)
        else { return }
        onFrame(image)
    }

    private static let jpegStart = Data([0xFF, 0xD8])

    /// Ends with the JPEG end marker, perhaps followed by the line break before the next part.
    private static func endsJPEG(_ d: Data) -> Bool {
        var end = d.endIndex
        while end > d.startIndex, d[d.index(before: end)] == 0x0A || d[d.index(before: end)] == 0x0D { end = d.index(before: end) }
        guard d.distance(from: d.startIndex, to: end) >= 4 else { return false }
        return d[d.index(end, offsetBy: -2)] == 0xFF && d[d.index(before: end)] == 0xD9
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        self.session = nil
        finished?.resume()
        finished = nil
    }

    private static func contentLength(_ header: String) -> Int? {
        for line in header.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}

/// Input on its way to the computer: one request in flight at a time, the next carrying
/// everything made meanwhile, so nothing overtakes anything. A backlog of pointer motion
/// is dropped; presses and keys never are.
@MainActor
final class LiveScreenInputs {
    private let api: API
    private let botId: String
    var onURL: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }

    private var pending: [Json] = []
    private var sending = false
    private let clock = ContinuousClock.now

    init(api: API, botId: String) {
        self.api = api
        self.botId = botId
    }

    func push(_ events: [Json]) {
        let ms = (ContinuousClock.now - clock).components
        let t = Double(ms.seconds) * 1000 + Double(ms.attoseconds) / 1e15
        for var e in events {
            e["t"] = .number(t.rounded())
            pending.append(e)
        }
        if pending.count > 600 { pending.removeAll { $0["kind"] == "move" } }
        Task { await flush() }
    }

    private func flush() async {
        if sending { return }
        sending = true
        defer { sending = false }
        while !pending.isEmpty {
            let batch = Array(pending.prefix(400))
            pending.removeFirst(batch.count)
            do {
                onURL(try await api.sendInputs(botId, batch.map { .object($0) }))
            } catch is CancellationError {
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}
