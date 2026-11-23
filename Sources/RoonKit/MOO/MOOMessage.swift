import Foundation

public struct MOOMessage: Equatable {
    public enum Verb: String, Equatable {
        case request = "REQUEST"
        case complete = "COMPLETE"
        case `continue` = "CONTINUE"
    }

    public let verb: Verb
    public let path: String              // for REQUEST: "service/method"; for COMPLETE/CONTINUE: status string e.g. "Success"
    public let requestId: Int?
    public let contentType: String?
    public let body: Data

    public enum ParseError: Error, Equatable {
        case missingHeader, malformedFirstLine, unknownVerb(String), notUTF8
    }

    public static func parse(_ bytes: Data) throws -> MOOMessage {
        // Roon's wire format uses LF (\n). Some implementations historically emit CRLF —
        // accept either on input by trying \n\n first, then falling back to \r\n\r\n.
        let separator: Range<Data.Index>
        let lineSeparator: String
        if let r = bytes.range(of: Data("\n\n".utf8)) {
            separator = r
            lineSeparator = "\n"
        } else if let r = bytes.range(of: Data("\r\n\r\n".utf8)) {
            separator = r
            lineSeparator = "\r\n"
        } else {
            throw ParseError.missingHeader
        }
        let headerData = bytes.prefix(upTo: separator.lowerBound)
        let body = bytes.suffix(from: separator.upperBound)

        guard let header = String(data: headerData, encoding: .utf8) else { throw ParseError.notUTF8 }
        let lines = header.components(separatedBy: lineSeparator)
        guard let first = lines.first else { throw ParseError.malformedFirstLine }

        // First line: "MOO/1 <VERB> <REST>"
        let firstParts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard firstParts.count == 3, firstParts[0] == "MOO/1" else { throw ParseError.malformedFirstLine }
        guard let verb = Verb(rawValue: String(firstParts[1])) else { throw ParseError.unknownVerb(String(firstParts[1])) }
        let rest = String(firstParts[2])

        var requestId: Int? = nil
        var contentType: String? = nil
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                switch key {
                case "request-id": requestId = Int(value)
                case "content-type": contentType = value
                default: break
                }
            }
        }
        return MOOMessage(verb: verb, path: rest, requestId: requestId, contentType: contentType, body: Data(body))
    }

    public static func request(path: String, requestId: Int, contentType: String?, body: Data) -> MOOMessage {
        MOOMessage(verb: .request, path: path, requestId: requestId, contentType: contentType, body: body)
    }

    public func encode() -> Data {
        // Roon's wire format uses LF (\n) line endings, NOT CRLF. Verified against
        // rust-roon-api/src/moo.rs::create_msg_string. Sending CRLF causes Roon Server
        // to drop the connection mid-handshake (URLError -1005).
        var lines: [String] = ["MOO/1 \(verb.rawValue) \(path)"]
        if let requestId { lines.append("Request-Id: \(requestId)") }
        if let contentType { lines.append("Content-Type: \(contentType)") }
        lines.append("Content-Length: \(body.count)")
        let header = lines.joined(separator: "\n") + "\n\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }
}
