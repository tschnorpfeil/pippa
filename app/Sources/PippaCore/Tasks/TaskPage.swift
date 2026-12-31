import Foundation

/// A web page as a source of news: its text, line by line, so that what is new is a line nobody saw before. Without
/// cookies, sign-in or scripts, and never an address inside the person's own network.
public enum TaskPage {
    /// The address as it is asked for. `nil`: not a public page.
    static func address(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https", PippaMCPBrowserTool.isAllowedURL(url) else { return nil }
        return url
    }

    /// `nil`: not reachable, or a page that shows nothing without scripts.
    public static func read(_ text: String) async -> TaskReading? {
        guard let url = address(text), let host = url.host(), await !PippaMCPBrowserTool.resolvesToPrivateAddress(host) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20; configuration.timeoutIntervalForResource = 40
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (bytes, response) = try? await session.bytes(for: request), let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType.map({ $0.hasPrefix("text/") || $0.hasSuffix("xml") || $0.hasSuffix("json") }) ?? true else { return nil }
        var data = Data()
        do { for try await byte in bytes { data.append(byte); if data.count >= 3_000_000 { break } } } catch { return nil }
        return reading(String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? "", from: url)
    }

    static func reading(_ page: String, from url: URL) -> TaskReading? {
        let shown = page.replacingOccurrences(of: #"(?is)<!--.*?-->|<(head|noscript|template|svg)\b[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
        var seen = Set<String>()
        let lines = TextReader.stripHTML(shown).split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { $0.count >= 3 && seen.insert($0).inserted }
        guard !lines.isEmpty else { return nil }
        return TaskReading(lines.prefix(TaskWatch.kept / 2).map { line in
            TaskEntry(id: TaskStep.digest(line), digest: "", content: TaskStep.canonical(["text": String(line.prefix(1000)), "url": url.absoluteString]))
        })
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, TaskPage.address(url.absoluteString) != nil, let host = url.host(), await !PippaMCPBrowserTool.resolvesToPrivateAddress(host) else { return nil }
            return request
        }
    }
}
