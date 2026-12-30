// When and how a redirect is followed: the rules of OkHttp's RetryAndFollowUpInterceptor (Apache 2.0, Square).

/// The next request, or nil when this answer is not a redirect to follow.
func redirect(_ r: HttpRequest, status: Int, headers: HttpHeaders) -> HttpRequest? {
    guard [300, 301, 302, 303, 307, 308].contains(status), let location = headers["Location"], !location.isEmpty else { return nil }
    var next = r
    next.url = resolve(location, against: r.url)
    if status <= 303 && r.method != "GET" && r.method != "HEAD" {     // 307 and 308 keep the method and body
        next.method = "GET"
        next.body = nil
        for name in ["Content-Type", "Content-Length", "Transfer-Encoding"] { next.headers.remove(name) }
    }
    // Credentials don't go to another scheme, host or port.
    if origin(next.url) != origin(r.url) { next.headers.remove("Authorization"); next.headers.remove("Cookie"); next.headers.remove("Host") }
    if leavesServer(from: r.url, to: next.url) { for name in usualLogins + r.privateHeaders { next.headers.remove(name) } }
    return next
}

/// Logins under the names that Plex, Jellyfin, Emby and many web services use.
private let usualLogins = ["Proxy-Authorization", "X-Plex-Token", "X-Emby-Token", "X-Emby-Authorization", "X-MediaBrowser-Token", "X-Api-Key", "Api-Key"]

/// True when a header holds a login: one of the usual names, or one the request lists in `privateHeaders`, whatever its case.
func carriesLogin(_ r: HttpRequest) -> Bool {
    let logins = Set((["Authorization", "Cookie"] + usualLogins + r.privateHeaders).map { $0.lowercased() })
    return r.headers.fields.contains { logins.contains($0.name.lowercased()) }
}

/// An address as an error may name it: a query, a fragment or a name before the host can hold a login.
func withoutLogin(_ url: String) -> String {
    let bare = url.prefix { $0 != "?" && $0 != "#" }
    guard let at = bare.lastIndex(of: "@") else { return String(bare) }
    let scheme = bare.firstIndex(of: ":").map { String(bare[...$0]) + "//" } ?? ""
    return scheme + bare[bare.index(after: at)...]
}

/// True when the new address is another server. The same one moving from http to https, both at their usual ports, is not.
func leavesServer(from old: String, to new: String) -> Bool {
    let a = origin(old), b = origin(new)
    if a == b { return false }
    let host = a.dropFirst("http://".count)
    return !(a.hasPrefix("http://") && !host.contains(":") && b == "https://" + host)
}

private func parts(_ url: String) -> (scheme: String, authority: String, path: String, query: String) {
    let url = url.prefix { $0 != "#" }
    guard let colon = url.firstIndex(of: ":") else { return ("", "", String(url), "") }
    var rest = url[url.index(after: colon)...]
    var authority = Substring()
    if rest.hasPrefix("//") {
        rest = rest.dropFirst(2)
        authority = rest.prefix { $0 != "/" && $0 != "?" }
        rest = rest.dropFirst(authority.count)
    }
    let path = rest.prefix { $0 != "?" }
    return (String(url[..<colon]), String(authority), String(path), String(rest.dropFirst(path.count)))
}

func origin(_ url: String) -> String {
    let p = parts(url), scheme = p.scheme.lowercased()
    var host = p.authority.split(separator: "@").last.map { $0.lowercased() } ?? ""
    let usual = scheme == "https" ? ":443" : ":80"
    if host.hasSuffix(usual) { host.removeLast(usual.count) }
    return scheme + "://" + host
}

/// RFC 3986, for what servers put in Location.
func resolve(_ location: String, against base: String) -> String {
    let b = parts(base)
    if let colon = location.firstIndex(of: ":"), colon != location.startIndex,
       location[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) { return String(location.prefix { $0 != "#" }) }
    if location.hasPrefix("//") { return b.scheme + ":" + location.prefix { $0 != "#" } }
    let l = String(location.prefix { $0 != "#" })
    let root = b.scheme + "://" + b.authority
    if l.isEmpty { return root + b.path + b.query }
    if l.hasPrefix("?") { return root + b.path + l }
    let path = String(l.prefix { $0 != "?" }), query = String(l.dropFirst(path.count))
    var whole = path
    if !path.hasPrefix("/") { whole = (b.path.lastIndex(of: "/").map { String(b.path[...$0]) } ?? "/") + path }
    var out: [Substring] = []
    let segments = whole.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
    for (i, s) in segments.enumerated() {
        if s == "." || s == ".." {
            if s == ".." && !out.isEmpty { out.removeLast() }
            if i == segments.count - 1 { out.append("") }
        } else {
            out.append(s)
        }
    }
    return root + "/" + out.joined(separator: "/") + query
}
