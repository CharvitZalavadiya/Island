import Foundation
import Testing
@testable import IslandCore

private func route(_ text: String) -> VoiceCommand { VoiceCommandRouter.route(text) }

private func url(_ string: String) -> URL { URL(string: string)! }

/// The text Claude is given: the transcript trimmed and otherwise unchanged.
private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

private func expectAsksClaude(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(route(text) == .askClaude(text: trimmed(text)), "\(text.debugDescription)", sourceLocation: sourceLocation)
}

// MARK: - open

@Test func openAnAppName() {
    guard case .open(let name, let site) = route("open Safari") else { Issue.record("not an open command"); return }
    #expect(name.lowercased() == "safari")
    #expect(site == nil)
}

@Test func openAKnownSiteCarriesItsAddress() {
    guard case .open(let name, let site) = route("open youtube") else { Issue.record("not an open command"); return }
    #expect(name.lowercased() == "youtube")
    #expect(site == url("https://www.youtube.com"))
}

@Test func everyKnownSiteHasItsAddress() {
    let expected: [(String, String)] = [
        ("youtube", "https://www.youtube.com"), ("google", "https://www.google.com"), ("gmail", "https://mail.google.com"),
        ("github", "https://github.com"), ("google calendar", "https://calendar.google.com"),
        ("google drive", "https://drive.google.com"), ("google maps", "https://maps.google.com"),
        ("linkedin", "https://www.linkedin.com"), ("netflix", "https://www.netflix.com"),
        ("wikipedia", "https://www.wikipedia.org"),
    ]
    for (spoken, address) in expected {
        guard case .open(let name, let site) = route("open \(spoken)") else { Issue.record("\(spoken): not an open command"); continue }
        #expect(name.lowercased() == spoken)
        #expect(site == url(address), "\(spoken)")
    }
}

@Test func openASpokenAddress() {
    guard case .open(_, let site) = route("open github dot com") else { Issue.record("not an open command"); return }
    #expect(site == url("https://github.com"))
    guard case .open(_, let typed) = route("open example.org") else { Issue.record("not an open command"); return }
    #expect(typed == url("https://example.org"))
    guard case .open(_, let sub) = route("open swift dot org") else { Issue.record("not an open command"); return }
    #expect(sub == url("https://swift.org"))
}

@Test func aFileNameGoesToClaudeNotToTheWeb() {
    // Typed or spoken, with an ending that is a file type, including those that are also real top-level domains.
    for text in ["open readme.md", "open readme dot md", "open script.py", "open report.pdf", "open notes.txt please",
                 "open data dot csv", "open the deploy.sh", "open Notes.app", "open archive dot zip", "open index.html",
                 "launch config.json", "open photo.HEIC", "open clip dot mov"] {
        expectAsksClaude(text)
    }
    #expect(VoiceCommandRouter.fileExtensions.isSuperset(of: ["md", "py", "sh", "app", "zip", "pdf"]))
}

@Test func realSiteEndingsStillOpenAsAddresses() {
    let expected: [(String, String)] = [
        ("open example.io", "https://example.io"), ("open claude dot ai", "https://claude.ai"),
        ("open web.dev", "https://web.dev"), ("open docs dot rs", "https://docs.rs"), ("open example.org", "https://example.org"),
        ("open github dot com", "https://github.com"),
    ]
    for (text, address) in expected {
        let spoken = String(text.dropFirst("open ".count))
        #expect(route(text) == .open(name: spoken, site: url(address)), "\(text)")
    }
    for ending in ["com", "org", "net", "io", "dev", "ai", "co", "me", "rs", "app.com"] {
        #expect(!VoiceCommandRouter.fileExtensions.contains(ending), "\(ending) is a site ending")
    }
}

@Test func anAddressNeedsAWordLikeTopLevelPart() {
    // No dot, a one-letter or numeric top-level part: these are app names, not addresses.
    for text in ["open safari", "open foo dot x", "open version 1 dot 2", "open dot com", "open foo dot", "open foo dot com slash"] {
        if case .open(_, let site) = route(text) { #expect(site == nil, "\(text)") }
    }
}

@Test func launchAndStartCountAsOpen() {
    for verb in ["launch", "start", "Launch", "START"] {
        guard case .open(let name, _) = route("\(verb) Notes") else { Issue.record("\(verb): not an open command"); continue }
        #expect(name.lowercased() == "notes")
    }
}

@Test func leadingPoliteWordsAreIgnored() {
    for text in ["please open safari", "hey island open safari", "can you open safari", "could you open safari",
                 "Hey Island, can you please open Safari", "please, open safari"] {
        guard case .open(let name, let site) = route(text) else { Issue.record("\(text): not an open command"); continue }
        #expect(name.lowercased() == "safari", "\(text)")
        #expect(site == nil)
    }
}

@Test func trailingPunctuationCaseAndSpacingDoNotMatter() {
    for text in ["OPEN YOUTUBE!", "open youtube.", "open youtube?", "  open   youtube  ", "Open YouTube!!"] {
        guard case .open(_, let site) = route(text) else { Issue.record("\(text): not an open command"); continue }
        #expect(site == url("https://www.youtube.com"), "\(text)")
    }
    guard case .open(let name, _) = route("open  safari  please") else { Issue.record("not an open command"); return }
    #expect(name == "safari")
}

@Test func theAppNameKeepsWhatWasSpokenWithSingleSpaces() {
    #expect(route("open  Visual   Studio Code") == .open(name: "Visual Studio Code", site: nil))
}

// MARK: - search

@Test func searchASite() {
    let expected = VoiceCommand.search(
        site: "youtube", query: "lo-fi beats", url: url("https://www.youtube.com/results?search_query=lo-fi%20beats"))
    #expect(route("search youtube for lo-fi beats") == expected)
    #expect(route("search for lo-fi beats on youtube") == expected)
    #expect(route("Search for lo-fi beats in YouTube.") == expected)
}

@Test func everySearchTemplateBuildsItsAddress() {
    #expect(route("search google for cats") == .search(site: "google", query: "cats", url: url("https://www.google.com/search?q=cats")))
    #expect(route("search github for swift testing")
        == .search(site: "github", query: "swift testing", url: url("https://github.com/search?q=swift%20testing")))
    #expect(route("search wikipedia for alan turing")
        == .search(site: "wikipedia", query: "alan turing", url: url("https://en.wikipedia.org/w/index.php?search=alan%20turing")))
    #expect(route("search google maps for coffee")
        == .search(site: "google maps", query: "coffee", url: url("https://www.google.com/maps/search/?api=1&query=coffee")))
    #expect(route("search for coffee in google maps")
        == .search(site: "google maps", query: "coffee", url: url("https://www.google.com/maps/search/?api=1&query=coffee")))
}

@Test func aSearchQueryStaysOneValueWhateverItHolds() {
    for query in ["rock & roll", "c# tutorial", "100% pure", "what? why not", "say \"hello\"", "a+b=c", "x/y\\z", "it's", "50% off #sale & more"] {
        guard case .search(_, let q, let built) = route("search google for \(query)") else { Issue.record("\(query): not a search"); continue }
        #expect(q == query)
        let parts = URLComponents(url: built, resolvingAgainstBaseURL: false)
        #expect(parts?.host == "www.google.com" && parts?.path == "/search", "\(query)")
        #expect(parts?.queryItems?.count == 1, "\(query)")
        #expect(parts?.queryItems?.first?.name == "q")
        #expect(parts?.queryItems?.first?.value == query, "\(query)")
        #expect(parts?.fragment == nil, "\(query)")
    }
}

@Test func theSentenceEndingIsNotPartOfTheQuery() {
    guard case .search(_, let q, _) = route("search google for what is swift?") else { Issue.record("not a search"); return }
    #expect(q == "what is swift")
}

@Test func aSearchQueryKeepsUnicode() {
    guard case .search(_, let q, let built) = route("search youtube for café 東京 😀") else { Issue.record("not a search"); return }
    #expect(q == "café 東京 😀")
    #expect(URLComponents(url: built, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "café 東京 😀")
    #expect(built.absoluteString.allSatisfy { $0.isASCII })
}

@Test func theMapsSearchKeepsItsFixedParameter() {
    guard case .search(_, _, let built) = route("search google maps for a&b") else { Issue.record("not a search"); return }
    let items = URLComponents(url: built, resolvingAgainstBaseURL: false)?.queryItems
    #expect(items?.count == 2)
    #expect(items?.first(where: { $0.name == "api" })?.value == "1")
    #expect(items?.first(where: { $0.name == "query" })?.value == "a&b")
}

@Test func searchWithoutATemplateSiteOrAQueryGoesToClaude() {
    for text in ["search youtube", "search youtube for", "search for", "search for on youtube", "search for cats on netflix",
                 "search netflix for cats", "search for cats", "search cats on youtube", "search", "search for lo-fi beats on",
                 "search youtube for and", "search youtube about cats"] {
        expectAsksClaude(text)
    }
}

@Test func aSearchThatChainsOtherStepsGoesToClaude() {
    expectAsksClaude("search youtube for lo-fi beats and then open gmail")
    expectAsksClaude("search google for cats, then open github")
    expectAsksClaude("search for lo-fi beats on youtube then email rahul")
}

@Test func aVeryLongSearchGoesToClaude() {
    expectAsksClaude("search google for " + String(repeating: "word ", count: 40))
}

// MARK: - everything else goes to Claude

@Test func aLongChainStartingWithOpenGoesToClaude() {
    expectAsksClaude("open iterm and create a new claude session then check jira")
    expectAsksClaude("Open iTerm and start a new claude session then check Jira.")
    expectAsksClaude("please open iterm and then check jira")
    expectAsksClaude("open safari then youtube")
    expectAsksClaude("open safari and chrome")
    expectAsksClaude("open safari, chrome")
    expectAsksClaude("open safari, then check mail")
    expectAsksClaude("open iterm and")
    expectAsksClaude("start a new claude session and check jira")
}

@Test func openWithMoreThanThreeWordsGoesToClaude() {
    expectAsksClaude("open the file called notes")
    expectAsksClaude("open one two three four")
    guard case .open = route("open one two three") else { Issue.record("three words is still an open"); return }
}

@Test func anythingElseGoesToClaude() {
    expectAsksClaude("schedule a meet with Rahul at 5pm tomorrow")
    expectAsksClaude("what's the weather")
    expectAsksClaude("  what's the weather?  ")
    #expect(route("") == .askClaude(text: ""))
    #expect(route("   \n\t ") == .askClaude(text: ""))
}

@Test func nearMissesAreNotSimpleCommands() {
    for text in ["open", "open ", "OPEN", "open!", "open.", "please", "please open", "hey island", "can you", "could you open?",
                 "opening safari", "reopen safari", "opensafari", "launcher", "starting a timer", "?!", "...", ",", "-", "!!!",
                 "hey island please", "please please", "open and", "open ,", "open then"] {
        expectAsksClaude(text)
    }
}

@Test func unicodeAndPunctuationSurvive() {
    let text = "  cuéntame un chiste — 你好! \"quoted\" `tick` $(rm -rf /) ; & # 😀\n  "
    #expect(route(text) == .askClaude(text: trimmed(text)))
    expectAsksClaude("open \"safari\" & `ls` ; $(x)")
    expectAsksClaude("line one\nline two")
    expectAsksClaude("-rf")
}

@Test func aVeryLongTranscriptIsHandledAndKeptWhole() {
    let long = String(repeating: "open safari and ", count: 5_000)
    #expect(route(long) == .askClaude(text: trimmed(long)))
    let noSpaces = String(repeating: "a", count: 100_000)
    #expect(route(noSpaces) == .askClaude(text: noSpaces))
}

@Test func newlinesBetweenWordsCountAsSpaces() {
    #expect(route("open\nsafari") == .open(name: "safari", site: nil))
}
