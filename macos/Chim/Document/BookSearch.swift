import Foundation

/// One full-book search match inside a decoded article.
public struct BookSearchHit: Identifiable, Hashable, Sendable {
    public let id: String
    /// Normalized archive path of the topic that contains the match.
    public let target: String
    /// Decoded article title (page `<title>`/first heading, otherwise the tree or path label).
    public let title: String
    /// Context around the match with whitespace already normalized.
    public let snippet: String
    public let matchedText: String
    /// UTF-16 offset of the match inside `snippet` (ready for `NSRange`).
    public let matchLocation: Int
    /// UTF-16 length of the match.
    public let matchLength: Int
    /// UTF-16 offset inside the article's visible text; `0` for title hits.
    public let textOffset: Int
    public let matchedInTitle: Bool

    public init(
        id: String,
        target: String,
        title: String,
        snippet: String,
        matchedText: String,
        matchLocation: Int,
        matchLength: Int,
        textOffset: Int,
        matchedInTitle: Bool
    ) {
        self.id = id
        self.target = target
        self.title = title
        self.snippet = snippet
        self.matchedText = matchedText
        self.matchLocation = matchLocation
        self.matchLength = matchLength
        self.textOffset = textOffset
        self.matchedInTitle = matchedInTitle
    }
}

/// Observable state of the full-book search.
public enum BookSearchState: Equatable, Sendable {
    case idle
    /// The in-memory index is still being built; `hits` are partial results.
    case indexing(progress: Double, hits: [BookSearchHit])
    case finished(hits: [BookSearchHit])
    case cancelled(hits: [BookSearchHit])
    case failed(hits: [BookSearchHit], message: String)

    /// Hits known so far, including partial results while indexing.
    public var hits: [BookSearchHit] {
        switch self {
        case .idle: return []
        case .indexing(_, let hits), .finished(let hits), .cancelled(let hits), .failed(let hits, _):
            return hits
        }
    }

    /// Indexing progress in 0...1 while indexing, otherwise `nil`.
    public var progress: Double? {
        if case .indexing(let progress, _) = self { return progress }
        return nil
    }

    public var isIndexing: Bool {
        if case .indexing = self { return true }
        return false
    }

    /// True until a finished/cancelled/failed result exists for the current query.
    public var isActive: Bool {
        switch self {
        case .idle: return false
        case .indexing, .finished, .cancelled, .failed: return true
        }
    }
}

/// One decoded article ready for matching. Kept only in memory.
struct IndexedArticle: Equatable, Sendable {
    let target: String
    let title: String
    let visibleText: String
}

/// Locale-independent (of interface/system settings) text matching for the book search.
enum BookSearchMatcher {
    /// A fixed locale for Unicode case folding. Cyrillic case-insensitive matching
    /// works for every user without consulting the interface or system language.
    static let foldingLocale = Locale(identifier: "ru_RU")

    /// Stable query normalization: whitespace collapsed, trimmed; case is preserved
    /// because matching is case-insensitive.
    static func normalizeQuery(_ query: String) -> String {
        HTMLTextExtraction.normalizedWhitespace(query)
    }

    /// All non-overlapping case-insensitive occurrences of `query` in `text`.
    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        var result: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            guard let found = text.range(
                of: query,
                options: [.caseInsensitive],
                range: searchStart..<text.endIndex,
                locale: foldingLocale
            ) else { break }
            result.append(found)
            searchStart = found.upperBound
            if found.isEmpty { break }
        }
        return result
    }

    /// Finds every hit across `articles`, preserving article order. Title matches in
    /// an article precede body-text matches in the same article.
    static func hits(query rawQuery: String, in articles: [IndexedArticle]) -> [BookSearchHit] {
        let query = normalizeQuery(rawQuery)
        guard !query.isEmpty else { return [] }
        var result: [BookSearchHit] = []
        for article in articles {
            result.append(contentsOf: Self.hits(query: query, in: article))
        }
        return result
    }

    static func hits(query: String, in article: IndexedArticle) -> [BookSearchHit] {
        guard !query.isEmpty else { return [] }
        var hits: [BookSearchHit] = []
        let titleRanges = ranges(of: query, in: article.title)
        for (ordinal, range) in titleRanges.enumerated() {
            let matched = String(article.title[range])
            let location = article.title.utf16.distance(from: article.title.startIndex, to: range.lowerBound)
            hits.append(BookSearchHit(
                id: "\(article.target)|title|\(ordinal)",
                target: article.target,
                title: article.title,
                snippet: article.title,
                matchedText: matched,
                matchLocation: location,
                matchLength: matched.utf16.count,
                textOffset: 0,
                matchedInTitle: true
            ))
        }
        let textRanges = ranges(of: query, in: article.visibleText)
        for (ordinal, range) in textRanges.enumerated() {
            let matched = String(article.visibleText[range])
            let snippet = makeSnippet(text: article.visibleText, match: range)
            let textOffset = article.visibleText.utf16.distance(
                from: article.visibleText.startIndex, to: range.lowerBound)
            hits.append(BookSearchHit(
                id: "\(article.target)|text|\(ordinal)",
                target: article.target,
                title: article.title,
                snippet: snippet.text,
                matchedText: matched,
                matchLocation: snippet.matchLocation,
                matchLength: matched.utf16.count,
                textOffset: textOffset,
                matchedInTitle: false
            ))
        }
        return hits
    }

    /// Builds a bounded snippet on word boundaries around `match`.
    static func makeSnippet(
        text: String,
        match: Range<String.Index>,
        radius: Int = 64
    ) -> (text: String, matchLocation: Int) {
        let startLimit = text.index(match.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        var start = startLimit
        if start > text.startIndex {
            while start < match.lowerBound, !text[start].isWhitespace {
                start = text.index(after: start)
            }
        }
        while start < match.lowerBound, text[start].isWhitespace {
            start = text.index(after: start)
        }
        let endLimit = text.index(match.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var end = endLimit
        if end < text.endIndex {
            while end > match.upperBound, !text[text.index(before: end)].isWhitespace {
                end = text.index(before: end)
            }
        }
        while end > match.upperBound, text[text.index(before: end)].isWhitespace {
            end = text.index(before: end)
        }
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        let before = prefix + String(text[start..<match.lowerBound])
        let after = String(text[match.upperBound..<end]) + suffix
        return (before + String(text[match]) + after, before.utf16.count)
    }
}
