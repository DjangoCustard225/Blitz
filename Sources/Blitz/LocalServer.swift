import Foundation
import Network
import Security

/// Minimal loopback-only web server: serves a fixed set of files by path.
final class LocalServer {
    struct File: Sendable {
        let type: String
        let size: UInt64
        /// Up to `count` bytes at an offset; nil on a read error.
        let read: @Sendable (UInt64, Int) -> Data?

        init(type: String, data: Data) {
            self.type = type
            self.size = UInt64(data.count)
            self.read = { offset, count in
                let start = Int(min(offset, UInt64(data.count)))
                return data.subdata(in: start..<min(data.count, start + count))
            }
        }

        init(type: String, size: UInt64, read: @escaping @Sendable (UInt64, Int) -> Data?) {
            self.type = type
            self.size = size
            self.read = read
        }
    }

    /// Handles a POST: the path and body in, the address to redirect to out.
    typealias Posted = @Sendable (String, Data) -> String?

    private var listener: NWListener?
    /// Connections run off the main thread, so sending a large IPA never stalls the interface.
    private let queue = DispatchQueue(label: "LocalServer", qos: .userInitiated)

    func start(port: UInt16, identity: SecIdentity?, files: [String: File],
               sent: @escaping @Sendable (String) -> Void = { _ in },
               posted: Posted? = nil) throws {
        let tcp = NWProtocolTCP.Options()
        let params: NWParameters
        if let identity, let secIdentity = sec_identity_create(identity) {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
            params = NWParameters(tls: tls, tcp: tcp)
        } else {
            params = NWParameters(tls: nil, tcp: tcp)
        }
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params)
        let queue = self.queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.read(connection, Data(), files, sent, posted)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private static func read(_ connection: NWConnection, _ buffer: Data,
                             _ files: [String: File],
                             _ sent: @escaping (String) -> Void, _ posted: Posted?) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let split = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<split.upperBound], as: UTF8.self)
                if head.hasPrefix("POST "), let posted {
                    // Wait for the whole body before answering.
                    let length = header("content-length", in: head).flatMap { Int($0) } ?? 0
                    let body = buffer[split.upperBound...]
                    if body.count >= length, length > 0 {
                        answer(connection, head, Data(body), posted)
                        return
                    }
                } else {
                    respond(connection, head, files, sent)
                    return
                }
            }
            if done || error != nil || buffer.count > 1 << 18 {
                connection.cancel()
            } else {
                read(connection, buffer, files, sent, posted)
            }
        }
    }

    /// The method and path on a request's first line.
    private static func target(of request: String) -> (method: String, path: String) {
        let parts = request.prefix { $0 != "\r\n" }.split(separator: " ").map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    /// The value of a header, named in lower case.
    private static func header(_ name: String, in request: String) -> String? {
        request.split(separator: "\r\n").first { $0.lowercased().hasPrefix(name + ":") }
            .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
    }

    private static func answer(_ connection: NWConnection, _ head: String, _ body: Data,
                               _ posted: Posted) {
        let reply: String
        if let location = posted(target(of: head).path, body) {
            // iOS expects a permanent redirect after a Profile Service reply.
            reply = "HTTP/1.1 301 Moved Permanently\r\nLocation: \(location)\r\n"
        } else {
            reply = "HTTP/1.1 400 Bad Request\r\n"
        }
        connection.send(content: Data((reply + "Content-Length: 0\r\nConnection: close\r\n\r\n").utf8),
                        contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func respond(_ connection: NWConnection, _ request: String,
                                _ files: [String: File],
                                _ sent: @escaping (String) -> Void) {
        let (method, path) = target(of: request)
        let file = files[path]
        // iOS resumes an interrupted app download with "Range: bytes=N-".
        var range: (start: UInt64, end: UInt64)?
        if let file, file.size > 0, let wanted = header("range", in: request) {
            let spec = wanted.drop { $0 != "=" }.dropFirst().split(separator: ",").first ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2, let start = UInt64(bounds[0].trimmingCharacters(in: .whitespaces)) {
                let end = UInt64(bounds[1].trimmingCharacters(in: .whitespaces)).map { min($0, file.size - 1) }
                    ?? file.size - 1
                if start <= end { range = (start, end) }
            }
        }
        var head: String
        if let file, let range {
            head = "HTTP/1.1 206 Partial Content\r\n"
            head += "Content-Range: bytes \(range.start)-\(range.end)/\(file.size)\r\n"
            head += "Content-Length: \(range.end - range.start + 1)\r\n"
        } else {
            head = "HTTP/1.1 \(file == nil ? "404 Not Found" : "200 OK")\r\n"
            head += "Content-Length: \(file?.size ?? 0)\r\n"
        }
        head += "Content-Type: \(file?.type ?? "text/plain")\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
        guard let file, method != "HEAD" else {
            connection.send(content: Data(head.utf8), contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        sendBody(connection, file, from: range?.start ?? 0, to: range.map { $0.end + 1 } ?? file.size, path, sent)
    }

    /// A piece of a file, being read on another thread.
    private final class Piece: @unchecked Sendable {
        let size: Int
        private let finished = DispatchGroup()
        private var data: Data?

        init(_ file: File, from offset: UInt64, to end: UInt64) {
            size = Int(min(UInt64(4 << 20), end > offset ? end - offset : 0))
            finished.enter()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                data = file.read(offset, size)
                finished.leave()
            }
        }

        func wait() -> Data? {
            finished.wait()
            return data
        }
    }

    /// Sends the body a piece at a time, reading the next one while the last is encrypted and
    /// sent, so even a large IPA is never held in memory whole.
    private static func sendBody(_ connection: NWConnection, _ file: File, from offset: UInt64, to end: UInt64,
                                 _ path: String, _ sent: @escaping (String) -> Void, ready: Piece? = nil) {
        let piece = ready ?? Piece(file, from: offset, to: end)
        guard let chunk = piece.wait(), chunk.count == piece.size else {
            connection.cancel() // the file could not be read: the client sees a short body
            return
        }
        let next = offset + UInt64(chunk.count)
        let last = next >= end
        let following = last ? nil : Piece(file, from: next, to: end)
        // Every piece is a complete send of its own. (A piece left "incomplete" holds back the
        // final one, which then never goes out: the download stalls just before the end.)
        connection.send(content: chunk, contentContext: last ? .finalMessage : .defaultMessage, isComplete: true,
                        completion: .contentProcessed { error in
            if error != nil {
                connection.cancel()
            } else if last {
                sent(path)
                connection.cancel()
            } else {
                sendBody(connection, file, from: next, to: end, path, sent, ready: following)
            }
        })
    }
}
