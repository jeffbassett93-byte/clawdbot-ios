import Foundation

struct RSSFeed: Identifiable {
    let id: Int64
    let url: String
    let title: String
    let isEnabled: Bool
    let lastFetchedAt: Date?
    let createdAt: Date
}

struct KnowledgeEntry: Identifiable {
    let id: Int64
    let source: String
    let title: String
    let summary: String
    let url: String
    let createdAt: Date
}

final class KnowledgeService {
    private let db: ClawdDatabase

    init(db: ClawdDatabase) {
        self.db = db
    }

    // MARK: - Feed management

    @discardableResult
    func addFeed(url: String, title: String) -> Int64 {
        db.addRSSFeed(url: url, title: title)
    }

    func removeFeed(id: Int64) {
        db.deleteRSSFeed(id: id)
    }

    func feeds() -> [RSSFeed] {
        db.fetchRSSFeeds()
    }

    // MARK: - Fetch all enabled feeds

    func fetchAllFeeds() async -> Int {
        let enabledFeeds = db.fetchRSSFeeds().filter { $0.isEnabled }
        var totalNew = 0
        for feed in enabledFeeds {
            let entries = await fetchFeed(url: feed.url)
            for entry in entries {
                let exists = db.knowledgeExists(url: entry.url)
                if !exists {
                    db.addKnowledge(source: feed.title.isEmpty ? feed.url : feed.title,
                                    title: entry.title,
                                    summary: entry.summary,
                                    url: entry.url)
                    totalNew += 1
                }
            }
            db.updateFeedLastFetched(id: feed.id)
        }
        return totalNew
    }

    // MARK: - Search knowledge

    func search(query: String, limit: Int = 10) -> [KnowledgeEntry] {
        db.searchKnowledge(query: query, limit: limit)
    }

    func recentKnowledge(limit: Int = 5) -> [KnowledgeEntry] {
        db.recentKnowledge(limit: limit)
    }

    func knowledgeCount() -> Int {
        db.knowledgeCount()
    }

    // MARK: - RSS parsing

    private func fetchFeed(url: String) async -> [(title: String, summary: String, url: String)] {
        guard let feedURL = URL(string: url) else { return [] }

        do {
            let (data, _) = try await URLSession.shared.data(from: feedURL)
            return parseRSS(data: data)
        } catch {
            print("[Knowledge] Feed fetch error for \(url): \(error.localizedDescription)")
            return []
        }
    }

    private func parseRSS(data: Data) -> [(title: String, summary: String, url: String)] {
        let parser = SimpleRSSParser(data: data)
        return parser.parse()
    }
}

// MARK: - Minimal RSS/Atom XML parser

private class SimpleRSSParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var items: [(title: String, summary: String, url: String)] = []

    private var inItem = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentDescription = ""
    private var currentLink = ""

    // Atom support
    private var isAtom = false
    private var inEntry = false

    init(data: Data) {
        self.data = data
    }

    func parse() -> [(title: String, summary: String, url: String)] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName: String?,
                attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()

        if currentElement == "feed" { isAtom = true }

        if currentElement == "item" || currentElement == "entry" {
            inItem = true
            inEntry = currentElement == "entry"
            currentTitle = ""
            currentDescription = ""
            currentLink = ""
        }

        // Atom link
        if inItem && currentElement == "link" && isAtom {
            if let href = attributeDict["href"] {
                currentLink = href
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentElement {
        case "title":
            currentTitle += string
        case "description", "summary", "content":
            currentDescription += string
        case "link":
            if !isAtom { currentLink += string }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName: String?) {
        let name = elementName.lowercased()
        if name == "item" || name == "entry" {
            let title = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = stripHTML(currentDescription).trimmingCharacters(in: .whitespacesAndNewlines)
            let link = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)

            if !title.isEmpty {
                let summary = desc.count > 500 ? String(desc.prefix(500)) + "..." : desc
                items.append((title: title, summary: summary, url: link))
            }
            inItem = false
        }
        currentElement = ""
    }

    private func stripHTML(_ html: String) -> String {
        guard let data = html.data(using: .utf8) else { return html }
        if let attributed = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil
        ) {
            return attributed.string
        }
        // Fallback: regex strip
        return html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
}
