import Testing
import Foundation
@testable import IslandCore

// The lyrics the widget board shows, the lookup that finds them, and which cards the board has.

// MARK: Reading LRC

@Test func timedLinesAreReadWithTheirStamps() {
    let lines = LRC.parse("[00:12.50] First line\n[01:02.00]Second line\n[10:00.250] Late")
    #expect(lines.map(\.text) == ["First line", "Second line", "Late"])
    #expect(lines.map(\.time) == [12.5, 62, 600.25])
}

@Test func tagsAndLinesWithoutAStampAreNotLyrics() {
    let text = "[ar:Someone]\n[ti:A Song]\n[length: 03:20]\n\nno stamp here\n[00:05.00] Hello"
    #expect(LRC.parse(text) == [LyricLine(time: 5, text: "Hello")])
}

@Test func severalStampsOnOneLineMakeSeveralLinesInTheOrderTheyAreSung() {
    let lines = LRC.parse("[00:10.00][01:30.00] Chorus\n[00:20.00] Verse")
    #expect(lines.map(\.text) == ["Chorus", "Verse", "Chorus"] && lines.map(\.time) == [10, 20, 90])
}

@Test func aPauseIsAnEmptyLineAndLinesWithTheSameStampKeepTheirOrder() {
    let lines = LRC.parse("[00:05.00]\n[00:08.00] A\n[00:08.00] B")
    #expect(lines.map(\.text) == ["", "A", "B"])
}

@Test func aBadStampIsNotTakenForOne() {
    #expect(LRC.parse("[1:99.00] too many seconds\n[xx:10.00] words\n[00:1x.00] words\n[-1:10.00] words").isEmpty)
    #expect(LRC.parse("[00:07:50] colon before the fraction") == [LyricLine(time: 7.5, text: "colon before the fraction")])
}

@Test func plainLyricsKeepTheirLinesWithoutBlankEnds() {
    let lines = LRC.plain("\n\nLine one\n\nLine two\n\n")
    #expect(lines.map(\.text) == ["Line one", "", "Line two"] && lines.allSatisfy { $0.time == 0 })
}

@Test func theCurrentLineIsTheLastOneThatHasStarted() {
    let lyrics = Lyrics(lines: LRC.parse("[00:10.00] A\n[00:20.00] B\n[00:30.00] C"), isSynced: true)
    #expect(lyrics.currentIndex(at: 0) == nil && lyrics.currentIndex(at: 9.99) == nil, "before the first line")
    #expect(lyrics.currentIndex(at: 10) == 0 && lyrics.currentIndex(at: 19.9) == 0)
    #expect(lyrics.currentIndex(at: 20) == 1 && lyrics.currentIndex(at: 29.9) == 1)
    #expect(lyrics.currentIndex(at: 30) == 2 && lyrics.currentIndex(at: 9_999) == 2)
    #expect(Lyrics(lines: LRC.plain("a\nb"), isSynced: false).currentIndex(at: 5) == nil, "lyrics that are not timed have no current line")
    #expect(Lyrics(lines: [], isSynced: true).currentIndex(at: 5) == nil)
}

// MARK: Finding lyrics

@Test func theLyricsRequestSendsOnlyWhatIsNeededAndNothingSecret() throws {
    let request = LyricsRequests.get(title: "Don't Stop Me Now", artist: "Queen", album: "Jazz", duration: 209.4)
    let url = try #require(request.url)
    let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(url.host == "lrclib.net" && url.path == "/api/get")
    #expect(items == ["track_name": "Don't Stop Me Now", "artist_name": "Queen", "album_name": "Jazz", "duration": "209"])
    #expect(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "User-Agent") != nil)
    let bare = LyricsRequests.get(title: "A+B & C", artist: "X", album: nil, duration: nil)
    #expect(bare.url?.query?.contains("track_name=A%2BB%20%26%20C") == true && bare.url?.query?.contains("album_name") == false && bare.url?.query?.contains("duration") == false)
}

@Test func timedLyricsArePreferredThenPlainOnesThenNothing() throws {
    let both = Data(#"{"instrumental":false,"plainLyrics":"Hello\nWorld","syncedLyrics":"[00:01.00] Hello\n[00:02.00] World"}"#.utf8)
    #expect(try LyricsDecoding.lookup(from: both) == .found(Lyrics(lines: [LyricLine(time: 1, text: "Hello"), LyricLine(time: 2, text: "World")], isSynced: true)))
    let plain = Data(#"{"plainLyrics":"Hello\nWorld","syncedLyrics":null}"#.utf8)
    #expect(try LyricsDecoding.lookup(from: plain) == .found(Lyrics(lines: LRC.plain("Hello\nWorld"), isSynced: false)))
    #expect(try LyricsDecoding.lookup(from: Data(#"{"instrumental":true,"plainLyrics":null,"syncedLyrics":null}"#.utf8)) == .instrumental)
    #expect(try LyricsDecoding.lookup(from: Data(#"{"plainLyrics":"","syncedLyrics":"[ar:x]"}"#.utf8)) == .notFound)
    #expect(try LyricsDecoding.lookup(from: Data("{}".utf8)) == .notFound)
    #expect(throws: LyricsError.unreadable) { try LyricsDecoding.lookup(from: Data("[1,2]".utf8)) }
}

// MARK: Cards

@Test func theSavedOrderIsKeptAndMissingCardsComeAfterInTheUsualOrder() {
    #expect(WidgetCards.order(from: []) == WidgetCardKind.allCases)
    #expect(WidgetCards.order(from: ["tasks", "nowPlaying"]) == [.tasks, .nowPlaying, .keepAwake, .focusTimer, .nextEvent, .systemStats])
    #expect(WidgetCards.order(from: ["tasks", "bogus", "tasks"]).first == .tasks && WidgetCards.order(from: ["tasks", "bogus", "tasks"]).count == WidgetCardKind.allCases.count)
}

@Test func onlySwitchedOnCardsAreActiveInTheSavedOrder() {
    #expect(WidgetCards.active(order: ["tasks", "nowPlaying"], on: ["nowPlaying", "tasks", "nope"]) == [.tasks, .nowPlaying])
    #expect(WidgetCards.active(order: [], on: []).isEmpty)
}

@Test func everyCardHasANameAndAPictureAndOnlyTheOnesWithTitlesAreMarkedPrivate() {
    #expect(Set(WidgetCardKind.allCases.map(\.title)).count == WidgetCardKind.allCases.count)
    #expect(WidgetCardKind.allCases.allSatisfy { !$0.symbol.isEmpty && !$0.summary.isEmpty })
    #expect(WidgetCardKind.allCases.filter(\.hasPrivateDetails) == [.nextEvent, .tasks])
    #expect(WidgetCardKind.allCases.contains(.keepAwake))
}

// MARK: Where the board sits

@Test func theBoardHasNineDistinctPlacesLaidOutLikeTheScreen() {
    #expect(WidgetPosition.allCases.count == 9 && Set(WidgetPosition.allCases.map(\.title)).count == 9)
    #expect(WidgetPosition.grid.count == 3 && WidgetPosition.grid.allSatisfy { $0.count == 3 })
    #expect(Set(WidgetPosition.grid.flatMap { $0 }) == Set(WidgetPosition.allCases))
    for (row, places) in WidgetPosition.grid.enumerated() {
        for (column, place) in places.enumerated() { #expect(place.row == row && place.column == column, "\(place)") }
    }
    #expect(WidgetPosition.topLeft.row == 0 && WidgetPosition.topLeft.column == 0)
    #expect(WidgetPosition.center.row == 1 && WidgetPosition.center.column == 1)
    #expect(WidgetPosition.bottomRight.row == 2 && WidgetPosition.bottomRight.column == 2)
    // The three that were the only choices before keep their saved names.
    #expect(WidgetPosition(rawValue: "bottomLeft") == .bottomLeft && WidgetPosition(rawValue: "bottomCenter") == .bottomCenter && WidgetPosition(rawValue: "bottomRight") == .bottomRight)
}

@Test func theWidgetSettingsStartOnWithTheCardsThatOnlyShowWhenTheyHaveSomethingToSay() throws {
    var settings = Settings()
    #expect(settings.widgetsEnabled && !settings.widgetLyrics && !settings.widgetShowDetails, "on, but nothing is sent anywhere and nothing private shows")
    #expect(settings.widgetActiveCards == [.nowPlaying, .keepAwake, .focusTimer] && settings.widgetPositionChoice == .bottomCenter)
    settings.widgetsEnabled = false
    settings.widgetCardOrder = ["tasks", "nowPlaying"]
    settings.widgetCardsOn = ["nowPlaying", "tasks"]
    settings.widgetPosition = WidgetPosition.topLeft.rawValue
    settings.widgetLyrics = true
    settings.widgetShowDetails = true
    let loaded = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
    #expect(!loaded.widgetsEnabled && loaded.widgetLyrics && loaded.widgetShowDetails)
    #expect(loaded.widgetActiveCards == [.tasks, .nowPlaying] && loaded.widgetPositionChoice == .topLeft)
    let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"appLockEnabled":true}"#.utf8))
    #expect(old.widgetsEnabled && old.widgetActiveCards == [.nowPlaying, .keepAwake, .focusTimer])
    var odd = Settings()
    odd.widgetPosition = "middle of nowhere"
    #expect(odd.widgetPositionChoice == .bottomCenter)
}

@Test func aFileWrittenWhenTheWidgetsStartedOffDoesNotKeepThemOff() throws {
    // The first version saved these two under other names, with "off" and "now playing only": they are left behind.
    let first = try JSONDecoder().decode(Settings.self, from: Data(#"{"widgetsEnabled":false,"widgetCardsOn":["nowPlaying"],"widgetPosition":"bottomRight"}"#.utf8))
    #expect(first.widgetsEnabled && first.widgetActiveCards == [.nowPlaying, .keepAwake, .focusTimer])
    #expect(first.widgetPositionChoice == .bottomRight, "what was chosen under the same name is kept")
}
