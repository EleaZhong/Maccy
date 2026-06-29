import XCTest
import Defaults
@testable import Maccy

class SearchTests: XCTestCase {
  let savedSearchMode = Defaults[.searchMode]
  var items: [Search.Searchable]!

  override func tearDown() {
    super.tearDown()
    Defaults[.searchMode] = savedSearchMode
  }

  @MainActor
  func testSimpleSearch() { // swiftlint:disable:this function_body_length
    Defaults[.searchMode] = Search.Mode.exact
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 8, to: 8, in: items[2])]
      )
    ])
    XCTAssertEqual(search("foo"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search("za"), [
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 9, in: items[1])]
      )
    ])
    XCTAssertEqual(search("yyy"), [
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [])
    XCTAssertEqual(search("m"), [])
  }

  // fzf-style fuzzy search (verified against `fzf --algo=v1`).
  @MainActor
  func testFuzzySearch() { // swiftlint:disable:this function_body_length
    Defaults[.searchMode] = Search.Mode.fuzzy
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    // Empty query returns everything, in order, with no highlights.
    XCTAssertEqual(objects(""), items)
    XCTAssertEqual(ranges(""), [[], [], []])

    // Contiguous match, highlighted as one range.
    XCTAssertEqual(objects("foo"), [items[0], items[1]])
    XCTAssertEqual(ranges("foo"), [
      [range(from: 0, to: 2, in: items[0])],
      [range(from: 0, to: 2, in: items[1])]
    ])

    // Gapped subsequence, highlighted per matched character.
    XCTAssertEqual(objects("fb"), [items[0], items[1]])
    XCTAssertEqual(ranges("fb"), [
      [range(from: 0, to: 0, in: items[0]), range(from: 4, to: 4, in: items[0])],
      [range(from: 0, to: 0, in: items[1]), range(from: 4, to: 4, in: items[1])]
    ])

    // Ranked by score: a 'z' at a word boundary outranks a mid-word 'z'.
    XCTAssertEqual(objects("z"), [items[1], items[2], items[0]])

    // Unlike Fuse, a real subsequence is required: "fbb" needs two 'b's,
    // which only items[0] ("foo bar baz") has.
    XCTAssertEqual(objects("fbb"), [items[0]])

    XCTAssertEqual(objects("yyy"), [items[2]])
    XCTAssertEqual(objects("za"), [items[1]])

    // No match: absent character, and characters present but out of order.
    XCTAssertEqual(objects("m"), [])
    XCTAssertEqual(objects("zzx"), [])
  }

  // Whitespace-separated terms are ANDed together.
  @MainActor
  func testFuzzySearchAndTerms() {
    Defaults[.searchMode] = Search.Mode.fuzzy
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    // Both terms match; each term's matches are highlighted.
    XCTAssertEqual(objects("foo baz"), [items[0], items[1]])
    XCTAssertEqual(ranges("foo baz"), [
      [range(from: 0, to: 2, in: items[0]), range(from: 8, to: 10, in: items[0])],
      [
        range(from: 0, to: 2, in: items[1]),
        range(from: 4, to: 5, in: items[1]),
        range(from: 8, to: 8, in: items[1])
      ]
    ])

    XCTAssertEqual(objects("xxx zzz"), [items[2]])

    // An item missing any term is excluded.
    XCTAssertEqual(objects("yyy foo"), [])
  }

  // Fuzzy search is always case-insensitive.
  @MainActor
  func testFuzzySearchCaseInsensitive() {
    Defaults[.searchMode] = Search.Mode.fuzzy
    items = [
      HistoryItemDecorator(historyItemWithTitle("Foo Bar")),
      HistoryItemDecorator(historyItemWithTitle("foobar"))
    ]

    // Query case affects neither matching nor ranking.
    XCTAssertEqual(objects("foo"), [items[1], items[0]])
    XCTAssertEqual(objects("Foo"), objects("foo"))
    XCTAssertEqual(objects("FOO"), objects("foo"))
    XCTAssertEqual(objects("Bar"), objects("bar"))
    XCTAssertEqual(objects("Fb"), objects("fb"))

    // A mixed-case query still matches both items.
    XCTAssertEqual(objects("FB"), [items[0], items[1]])
  }

  @MainActor
  func testRegexpSearch() { // swiftlint:disable:this function_body_length
    Defaults[.searchMode] = Search.Mode.regexp
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z+"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      )
    ])
    XCTAssertEqual(search("z*"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 0, to: -1, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 0, to: -1, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 0, to: -1, in: items[2])]
      )
    ])
    XCTAssertEqual(search("^foo"), [
      Search.SearchResult(
        score: nil,
        object: items[0], ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1], ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search(" za"), [
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 7, to: 9, in: items[1])]
      )
    ])
    XCTAssertEqual(search("[y]+"), [
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [])
    XCTAssertEqual(search("m"), [])
  }

  private func search(_ string: String) -> [Search.SearchResult] {
    return Search().search(string: string, within: items)
  }

  private func objects(_ string: String) -> [HistoryItemDecorator] {
    return search(string).map(\.object)
  }

  private func ranges(_ string: String) -> [[Range<String.Index>]] {
    return search(string).map(\.ranges)
  }

  // swiftlint:disable:next identifier_name
  private func range(from: Int, to: Int, in item: HistoryItemDecorator) -> Range<String.Index> {
    let startIndex = item.title.startIndex
    let lowerBound = item.title.index(startIndex, offsetBy: from)
    let upperBound = item.title.index(startIndex, offsetBy: to + 1)

    return lowerBound..<upperBound
  }

  @MainActor
  private func historyItemWithTitle(_ value: String?) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value?.data(using: .utf8)
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }
}
