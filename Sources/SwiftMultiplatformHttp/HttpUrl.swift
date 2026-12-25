/// An address in parts, like OkHttp's. Names and values are given as they are and escaped here:
///
///     HttpUrl("https://api.example.com/v1").addPathSegment(user).addQueryParameter("q", "Amélie & co")
///     // https://api.example.com/v1/rob?q=Am%C3%A9lie%20%26%20co
public struct HttpUrl: Hashable, Sendable, CustomStringConvertible {
    private var path: String
    private var query: String

    /// `base` is an address as it is, with or without a path and a query.
    public init(_ base: String) {
        let parts = base.prefix { $0 != "#" }.split(separator: "?",          // a fragment is not sent, and would swallow what is added
                                maxSplits: 1, omittingEmptySubsequences: false)
        path = String(parts.first ?? "")
        query = parts.count > 1 ? String(parts[1]) : ""
    }

    /// One more part of the path. A "/" in it is escaped, so it can't lead to another place.
    public func addPathSegment(_ segment: String) -> HttpUrl {
        if segment == "." || segment == ".." { return self }          // dot segments are resolved on the way, so none is added
        var url = self
        url.path += (path.hasSuffix("/") ? "" : "/") + Self.escape(segment)
        return url
    }

    /// One more `name=value`. Nothing is added when the value is nil.
    public func addQueryParameter(_ name: String, _ value: String?) -> HttpUrl {
        guard let value else { return self }
        var url = self
        url.query += (query.isEmpty ? "" : "&") + Self.escape(name) + "=" + Self.escape(value)
        return url
    }

    public var description: String { query.isEmpty ? path : path + "?" + query }

    /// Everything but letters, digits and -._~ as %XX (RFC 3986).
    public static func escape(_ text: String) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var escaped: [UInt8] = []
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "0") ... UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
                escaped.append(byte)
            default: escaped += [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]]
            }
        }
        return String(decoding: escaped, as: UTF8.self)
    }
}

extension HttpRequest {
    public init(_ url: HttpUrl, method: String = "GET", headers: HttpHeaders = [:], body: [UInt8]? = nil) {
        self.init(url.description, method: method, headers: headers, body: body)
    }
}
