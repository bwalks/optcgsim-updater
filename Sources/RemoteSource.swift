import Foundation

struct RemoteInfo {
    var downloadURL: URL
    var version: String
    var size: Int64
    var patchNotesTitle: String?
    var patchNotesURL: String?
}

enum RemoteError: LocalizedError {
    case noMacLink, badZip(String), http(Int)
    var errorDescription: String? {
        switch self {
        case .noMacLink: return "Could not find the Mac download link on optcgsim.com"
        case .badZip(let s): return "Could not read the version from the Mac zip: \(s)"
        case .http(let c): return "Server returned HTTP \(c)"
        }
    }
}

/// Finds the current Mac build on optcgsim.com and reads its version
/// from the zip's top-level folder name (e.g. "1.45b_Mac/") using small
/// HTTP range requests, so nothing large is downloaded just to check.
enum RemoteSource {
    /// `-SiteURL` overrides the site for testing.
    static var siteURL: URL {
        UserDefaults.standard.string(forKey: "SiteURL").flatMap(URL.init(string:)) ?? URL(string: "https://optcgsim.com/")!
    }
    static let feedURL = URL(string: "https://optcgsim.com/feed/")!

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "OPTCGSimUpdater/1.0 (macOS)"]
        return URLSession(configuration: c)
    }()

    static func fetch(fallbackURL: String?) async throws -> RemoteInfo {
        var url: URL
        do {
            url = try await findMacDownloadURL()
        } catch {
            guard let f = fallbackURL, let u = URL(string: f) else { throw error }
            Log.write("Site scrape failed (\(error.localizedDescription)); using last known link")
            url = u
        }
        let (version, size) = try await readZipVersion(url)
        let notes = try? await latestPatchNotes()
        return RemoteInfo(downloadURL: url, version: version, size: size,
                          patchNotesTitle: notes?.0, patchNotesURL: notes?.1)
    }

    static func findMacDownloadURL() async throws -> URL {
        let (data, resp) = try await session.data(from: siteURL)
        try check(resp)
        let html = String(decoding: data, as: UTF8.self)
        // Prefer the Dropbox link whose filename ends in Mac.zip (the "Main Download" for Mac).
        let pattern = #"href="(https://www\.dropbox\.com/[^"]*Mac[^"]*\.zip[^"]*)""#
        let re = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        guard let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else { throw RemoteError.noMacLink }
        var link = String(html[r])
            .replacingOccurrences(of: "&#038;", with: "&")
            .replacingOccurrences(of: "&amp;", with: "&")
        if !link.contains("dl=1") { link += link.contains("?") ? "&dl=1" : "?dl=1" }
        guard let u = URL(string: link) else { throw RemoteError.noMacLink }
        return u
    }

    private static func range(_ url: URL, _ a: Int64, _ b: Int64) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.setValue("bytes=\(a)-\(b)", forHTTPHeaderField: "Range")
        let (data, resp) = try await session.data(for: req)
        guard let h = resp as? HTTPURLResponse else { throw RemoteError.http(-1) }
        guard h.statusCode == 206 else { throw RemoteError.http(h.statusCode) }
        return (data, h)
    }

    static func readZipVersion(_ url: URL) async throws -> (String, Int64) {
        // 1. Total size from Content-Range of a 1-byte request.
        let (_, h0) = try await range(url, 0, 0)
        guard let cr = h0.value(forHTTPHeaderField: "Content-Range"),
              let total = Int64(cr.split(separator: "/").last ?? "") else {
            throw RemoteError.badZip("no Content-Range")
        }
        // 2. End of central directory record lives in the last ~64KB.
        let tailLen: Int64 = min(total, 70_000)
        let (tail, _) = try await range(url, total - tailLen, total - 1)
        let t = [UInt8](tail)
        guard let eocd = lastIndex(of: [0x50, 0x4B, 0x05, 0x06], in: t) else { throw RemoteError.badZip("no EOCD") }
        var cdOffset = Int64(le32(t, eocd + 16))
        if cdOffset == 0xFFFF_FFFF, let z = lastIndex(of: [0x50, 0x4B, 0x06, 0x06], in: t) {
            cdOffset = Int64(le64(t, z + 48))
        }
        // 3. First few central-directory entries give us the top folder name.
        let (cd, _) = try await range(url, cdOffset, min(cdOffset + 8191, total - 1))
        let c = [UInt8](cd)
        var p = 0
        var firstTop: String?
        while p + 46 <= c.count, c[p] == 0x50, c[p+1] == 0x4B, c[p+2] == 0x01, c[p+3] == 0x02 {
            let n = Int(le16(c, p + 28)), e = Int(le16(c, p + 30)), k = Int(le16(c, p + 32))
            guard p + 46 + n <= c.count else { break }
            let name = String(decoding: c[(p + 46)..<(p + 46 + n)], as: UTF8.self)
            let top = String(name.split(separator: "/").first ?? "")
            if !top.isEmpty, !top.hasPrefix("__MACOSX") {
                if firstTop == nil { firstTop = top }
                if top.hasSuffix("_Mac") { return (String(top.dropLast(4)), total) }
            }
            p += 46 + n + e + k
        }
        if let f = firstTop { return (f, total) }
        throw RemoteError.badZip("no entries")
    }

    static func latestPatchNotes() async throws -> (String, String)? {
        let (data, resp) = try await session.data(from: feedURL)
        try check(resp)
        let xml = String(decoding: data, as: UTF8.self)
        let re = try NSRegularExpression(pattern: #"<item>\s*<title>([^<]+)</title>\s*<link>([^<]+)</link>"#)
        guard let m = re.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let t = Range(m.range(at: 1), in: xml), let l = Range(m.range(at: 2), in: xml) else { return nil }
        let title = String(xml[t]).replacingOccurrences(of: "&#8211;", with: "–").replacingOccurrences(of: "&amp;", with: "&")
        return (title, String(xml[l]))
    }

    private static func check(_ resp: URLResponse) throws {
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw RemoteError.http(h.statusCode) }
    }
    private static func le16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i+1]) << 8 }
    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(le16(b, i)) | UInt32(le16(b, i+2)) << 16 }
    private static func le64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(le32(b, i)) | UInt64(le32(b, i+4)) << 32 }
    private static func lastIndex(of sig: [UInt8], in b: [UInt8]) -> Int? {
        guard b.count >= sig.count + 20 else { return nil }
        var i = b.count - 22
        while i >= 0 { if Array(b[i..<(i+4)]) == sig { return i }; i -= 1 }
        return nil
    }
}
