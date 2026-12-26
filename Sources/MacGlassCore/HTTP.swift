import Foundation

public struct HTTPRequest: Equatable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]

    public enum ParseError: Error { case malformed, tooLarge }
    public static let maxHeaderBytes = 32 * 1024

    /// Returns nil while the header block is still incomplete.
    public static func parse(_ data: Data) throws -> (request: HTTPRequest, consumed: Int)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > maxHeaderBytes { throw ParseError.tooLarge }
            return nil
        }
        guard let text = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { throw ParseError.malformed }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { throw ParseError.malformed }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw ParseError.malformed }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var query: [String: String] = [:]
        if target.count == 2 {
            for pair in target[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                query[String(kv[0])] = kv.count == 2 ? (String(kv[1]).removingPercentEncoding ?? "") : ""
            }
        }
        let request = HTTPRequest(method: String(first[0]), path: String(target[0]).removingPercentEncoding ?? "/",
                                  query: query, headers: headers)
        return (request, data.distance(from: data.startIndex, to: end.upperBound))
    }

    public var isWebSocketUpgrade: Bool {
        headers["upgrade"]?.lowercased() == "websocket" && headers["sec-websocket-key"] != nil
    }
}

public enum HTTPResponse {
    public static func make(status: Int, reason: String, headers: [(String, String)] = [], body: Data = Data()) -> Data {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(body.count)\r\n\r\n"
        return Data(head.utf8) + body
    }

    public static func contentType(forPath path: String) -> String {
        switch (path as NSString).pathExtension {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "webmanifest": return "application/manifest+json"
        case "png": return "image/png"
        case "svg": return "image/svg+xml"
        default: return "application/octet-stream"
        }
    }

    /// Maps a URL path to a file inside `root`, refusing anything that escapes it.
    public static func resolve(path: String, root: URL) -> URL? {
        let relative = path == "/" ? "index.html" : String(path.drop(while: { $0 == "/" }))
        guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return nil }
        let file = root.appendingPathComponent(relative).resolvingSymlinksInPath()
        let base = root.resolvingSymlinksInPath().path
        return file.path.hasPrefix(base + "/") ? file : nil
    }
}
