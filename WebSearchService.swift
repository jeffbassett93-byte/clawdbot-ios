import Foundation

struct SearchResult {
    let title: String
    let snippet: String
    let url: String
}

final class WebSearchService {
    private let db: ClawdDatabase
    private let allowlistedDomains: [String] = [
        "wikipedia.org",
        "britannica.com",
        "developer.apple.com",
        "developer.mozilla.org",
        "swift.org",
        "learn.microsoft.com",
        "docs.microsoft.com",
        "khanacademy.org",
        "coursera.org",
        "edx.org",
        "mit.edu",
        "stanford.edu",
        "harvard.edu",
        "openai.com",
        "anthropic.com",
        "nasa.gov",
        "cdc.gov",
        "who.int",
        "nih.gov",
        "mayoclinic.org"
    ]

    init(db: ClawdDatabase) {
        self.db = db
    }

    var isEnabled: Bool {
        db.getProfile(key: "web_search_enabled", default: "off") == "on"
    }

    // MARK: - DuckDuckGo Instant Answers (no API key required)

    func search(query: String) async -> [SearchResult] {
        guard isEnabled else { return [] }
        return await performSearch(query: query)
    }

    // MARK: - Search + store to knowledge

    func searchAndLearn(query: String) async -> [SearchResult] {
        let results = await search(query: query)
        for result in results.prefix(5) {
            if !result.snippet.isEmpty {
                db.addKnowledge(source: "web_search",
                                title: result.title,
                                summary: result.snippet,
                                url: result.url)
            }
        }
        return results
    }

    private func performSearch(query: String) async -> [SearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.duckduckgo.com/?q=\(encoded)&format=json&no_html=1&skip_disambig=1") else {
            return []
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            return parseDDGResponse(data: data, query: trimmed)
        } catch {
            print("[Search] DuckDuckGo error: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Safe allowlisted search (passive learning)

    func searchAllowlisted(query: String) async -> [SearchResult] {
        let results = await performSearch(query: query)
        return results.filter { isAllowlisted(urlString: $0.url) }
    }

    func searchAllowlistedAndLearn(query: String) async -> [SearchResult] {
        let results = await searchAllowlisted(query: query)
        for result in results.prefix(5) {
            guard !result.snippet.isEmpty else { continue }
            guard !result.url.isEmpty else { continue }
            if db.knowledgeExists(url: result.url) { continue }
            let source = allowlistedSource(from: result.url)
            db.addKnowledge(source: source,
                            title: result.title,
                            summary: result.snippet,
                            url: result.url)
        }
        return results
    }

    func allowlistedSources() -> [String] {
        allowlistedDomains
    }

    // MARK: - Parse DuckDuckGo JSON

    private func parseDDGResponse(data: Data, query: String) -> [SearchResult] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var results: [SearchResult] = []

        // Abstract (main answer)
        if let abstract = json["Abstract"] as? String, !abstract.isEmpty {
            let title = (json["Heading"] as? String) ?? query
            let url = (json["AbstractURL"] as? String) ?? ""
            results.append(SearchResult(title: title, snippet: abstract, url: url))
        }

        // Answer (direct computation)
        if let answer = json["Answer"] as? String, !answer.isEmpty {
            results.append(SearchResult(title: "Answer", snippet: answer, url: ""))
        }

        // Related topics
        if let topics = json["RelatedTopics"] as? [[String: Any]] {
            for topic in topics.prefix(5) {
                if let text = topic["Text"] as? String, !text.isEmpty {
                    let firstURL = (topic["FirstURL"] as? String) ?? ""
                    let topicTitle = text.count > 80 ? String(text.prefix(80)) + "..." : text
                    results.append(SearchResult(title: topicTitle, snippet: text, url: firstURL))
                }
            }
        }

        return results
    }

    private func isAllowlisted(urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return allowlistedDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    private func allowlistedSource(from urlString: String) -> String {
        guard let host = URL(string: urlString)?.host?.lowercased(), !host.isEmpty else {
            return "safe_search"
        }
        return "safe_search:\(host)"
    }
}
