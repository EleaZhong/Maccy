import AppKit
import Defaults

class Search {
  enum Mode: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
    case exact
    case fuzzy
    case regexp
    case mixed

    var id: Self { self }

    var description: String {
      switch self {
      case .exact:
        return NSLocalizedString("Exact", tableName: "GeneralSettings", comment: "")
      case .fuzzy:
        return NSLocalizedString("Fuzzy", tableName: "GeneralSettings", comment: "")
      case .regexp:
        return NSLocalizedString("Regex", tableName: "GeneralSettings", comment: "")
      case .mixed:
        return NSLocalizedString("Mixed", tableName: "GeneralSettings", comment: "")
      }
    }
  }

  struct SearchResult: Equatable {
    var score: Double?
    var object: Searchable
    var ranges: [Range<String.Index>] = []
  }

  typealias Searchable = HistoryItemDecorator

  private let fuzzySearchLimit = 5_000

  func search(string: String, within: [Searchable]) -> [SearchResult] {
    guard !string.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }

    switch Defaults[.searchMode] {
    case .mixed:
      return mixedSearch(string: string, within: within)
    case .regexp:
      return simpleSearch(string: string, within: within, options: .regularExpression)
    case .fuzzy:
      return fuzzySearch(string: string, within: within)
    default:
      return simpleSearch(string: string, within: within, options: .caseInsensitive)
    }
  }

  // fzf-style fuzzy search. Whitespace-separated terms are ANDed together;
  // each term must match the title as a subsequence. Results are ranked by the
  // summed fzf score (higher is better), with shorter titles winning ties.
  private func fuzzySearch(string: String, within: [Searchable]) -> [SearchResult] {
    let terms = string.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !terms.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }

    let results = within.compactMap { fuzzySearch(terms: terms, in: $0.title, of: $0) }
    return results.sorted {
      ($0.score ?? 0) != ($1.score ?? 0)
        ? ($0.score ?? 0) > ($1.score ?? 0)
        : $0.object.title.count < $1.object.title.count
    }
  }

  private func fuzzySearch(terms: [String], in title: String, of item: Searchable) -> SearchResult? {
    let haystack = Array(title.prefix(fuzzySearchLimit))

    var totalScore = 0
    var positions: Set<Int> = []
    for term in terms {
      guard let match = FzfMatch.match(query: term, in: haystack) else {
        return nil // AND semantics: every term must match
      }
      totalScore += match.score
      positions.formUnion(match.positions)
    }

    return SearchResult(
      score: Double(totalScore),
      object: item,
      ranges: ranges(from: positions, in: title)
    )
  }

  // Merge matched character offsets into contiguous ranges for highlighting.
  private func ranges(from positions: Set<Int>, in title: String) -> [Range<String.Index>] {
    guard !positions.isEmpty else { return [] }

    let sorted = positions.sorted()
    var ranges: [Range<String.Index>] = []
    var lower = sorted[0]
    var upper = sorted[0]
    for offset in sorted.dropFirst() {
      if offset == upper + 1 {
        upper = offset
      } else {
        ranges.append(range(lower, upper, in: title))
        lower = offset
        upper = offset
      }
    }
    ranges.append(range(lower, upper, in: title))
    return ranges
  }

  private func range(_ lower: Int, _ upper: Int, in title: String) -> Range<String.Index> {
    let start = title.index(title.startIndex, offsetBy: lower)
    let end = title.index(title.startIndex, offsetBy: upper + 1)
    return start..<end
  }

  private func simpleSearch(
    string: String,
    within: [Searchable],
    options: NSString.CompareOptions
  ) -> [SearchResult] {
    return within.compactMap { simpleSearch(for: string, in: $0.title, of: $0, options: options) }
  }

  private func simpleSearch(
    for string: String,
    in searchString: String,
    of item: Searchable,
    options: NSString.CompareOptions
  ) -> SearchResult? {
    if let range = searchString.range(of: string, options: options, range: nil, locale: nil) {
      return SearchResult(object: item, ranges: [range])
    } else {
      return nil
    }
  }

  private func mixedSearch(string: String, within: [Searchable]) -> [SearchResult] {
    var results = simpleSearch(string: string, within: within, options: .caseInsensitive)
    guard results.isEmpty else {
      return results
    }

    results = simpleSearch(string: string, within: within, options: .regularExpression)
    guard results.isEmpty else {
      return results
    }

    results = fuzzySearch(string: string, within: within)
    guard results.isEmpty else {
      return results
    }

    return []
  }
}

// fzf-style fuzzy matcher: a port of fzf's FuzzyMatchV1 scoring
// (junegunn/fzf, src/algo/algo.go). Matches the query as a subsequence and
// scores it, rewarding word-boundary starts, camelCase boundaries, and
// consecutive runs. Smart-case: case-insensitive unless the query contains an
// uppercase letter. Returns the matched character offsets for highlighting.
enum FzfMatch {
  struct Result {
    let score: Int
    let positions: [Int]
  }

  private static let scoreMatch = 16
  private static let scoreGapStart = -3
  private static let scoreGapExtension = -1
  private static let bonusBoundary = scoreMatch / 2                          // 8
  private static let bonusNonWord = scoreMatch / 2                          // 8
  private static let bonusCamel123 = bonusBoundary + scoreGapExtension       // 7
  private static let bonusConsecutive = -(scoreGapStart + scoreGapExtension) // 4
  private static let bonusFirstCharMultiplier = 2
  private static let bonusBoundaryWhite = bonusBoundary + 2                   // 10, after whitespace / line start
  private static let bonusBoundaryDelimiter = bonusBoundary + 1              // 9, after / , : ; |
  private static let delimiters: Set<Character> = ["/", ",", ":", ";", "|"]

  private enum CharClass {
    case white
    case nonWord
    case delimiter
    case lower
    case upper
    case letter
    case number
  }

  static func match(query: String, in text: [Character]) -> Result? {
    let pattern = Array(query)
    guard !pattern.isEmpty else { return Result(score: 0, positions: []) }

    let caseSensitive = pattern.contains { $0.isUppercase }

    // Forward pass: greedily find the first subsequence match to locate its end.
    var pidx = 0
    var sidx = -1
    var eidx = -1
    for index in text.indices where equal(text[index], pattern[pidx], caseSensitive: caseSensitive) {
      if sidx < 0 { sidx = index }
      pidx += 1
      if pidx == pattern.count {
        eidx = index + 1
        break
      }
    }
    guard sidx >= 0, eidx >= 0 else { return nil }

    // Backward pass: tighten the start to the shortest matching window.
    pidx -= 1
    var index = eidx - 1
    while index >= sidx {
      if equal(text[index], pattern[pidx], caseSensitive: caseSensitive) {
        pidx -= 1
        if pidx < 0 {
          sidx = index
          break
        }
      }
      index -= 1
    }

    return calculateScore(
      pattern: pattern,
      text: text,
      sidx: sidx,
      eidx: eidx,
      caseSensitive: caseSensitive
    )
  }

  private static func calculateScore(
    pattern: [Character],
    text: [Character],
    sidx: Int,
    eidx: Int,
    caseSensitive: Bool
  ) -> Result {
    var pidx = 0
    var score = 0
    var inGap = false
    var consecutive = 0
    var firstBonus = 0
    var positions: [Int] = []
    var prevClass: CharClass = sidx > 0 ? charClass(text[sidx - 1]) : .white // line start = whitespace boundary

    for index in sidx..<eidx {
      let char = text[index]
      let cls = charClass(char)
      if pidx < pattern.count, equal(char, pattern[pidx], caseSensitive: caseSensitive) {
        positions.append(index)
        score += scoreMatch
        var bonus = bonusFor(prev: prevClass, cur: cls)
        if consecutive == 0 {
          firstBonus = bonus
        } else {
          if bonus >= bonusBoundary, bonus > firstBonus {
            firstBonus = bonus
          }
          bonus = max(max(bonus, firstBonus), bonusConsecutive)
        }
        score += pidx == 0 ? bonus * bonusFirstCharMultiplier : bonus
        inGap = false
        consecutive += 1
        pidx += 1
      } else {
        score += inGap ? scoreGapExtension : scoreGapStart
        inGap = true
        consecutive = 0
        firstBonus = 0
      }
      prevClass = cls
    }

    return Result(score: score, positions: positions)
  }

  private static func bonusFor(prev: CharClass, cur: CharClass) -> Int {
    if cur != .white { // start of a word: bonus depends on the preceding char
      switch prev {
      case .white: return bonusBoundaryWhite
      case .delimiter: return bonusBoundaryDelimiter
      case .nonWord: return bonusBoundary
      default: break
      }
    }
    if (prev == .lower && cur == .upper) || (prev != .number && cur == .number) {
      return bonusCamel123 // camelCase or letter-to-number boundary
    }
    switch cur {
    case .nonWord, .delimiter: return bonusNonWord
    case .white: return bonusBoundaryWhite
    default: return 0
    }
  }

  private static func charClass(_ char: Character) -> CharClass {
    if char.isLowercase { return .lower }
    if char.isUppercase { return .upper }
    if char.isNumber { return .number }
    if char.isLetter { return .letter }
    if char.isWhitespace { return .white }
    if delimiters.contains(char) { return .delimiter }
    return .nonWord
  }

  private static func equal(_ lhs: Character, _ rhs: Character, caseSensitive: Bool) -> Bool {
    if lhs == rhs { return true }
    if caseSensitive { return false }
    if let lvalue = lhs.asciiValue, let rvalue = rhs.asciiValue {
      let llower = (lvalue >= 65 && lvalue <= 90) ? lvalue + 32 : lvalue
      let rlower = (rvalue >= 65 && rvalue <= 90) ? rvalue + 32 : rvalue
      return llower == rlower
    }
    return lhs.lowercased() == rhs.lowercased()
  }
}
