import Foundation
import Testing
@testable import IslandCore

// App lock's pure parts: how the password is kept and checked, when a locked app asks again, and the pause after wrong tries.

// MARK: Password

@Test func aPasswordIsKeptAsASaltedHashAndNotAsTheWords() throws {
    let record = try #require(AppLockPassword.makeRecord(for: "tiger-lily", rounds: 10_000))
    #expect(record.isValid)
    #expect(record.hash.count == 32 && record.salt.count == 16)
    let stored = try String(data: JSONEncoder().encode(record), encoding: .utf8) ?? ""
    #expect(!stored.contains("tiger-lily"), "the file must not hold the password itself")
    #expect(AppLockPassword.matches("tiger-lily", record: record))
}

@Test func onlyTheRightPasswordMatches() throws {
    let record = try #require(AppLockPassword.makeRecord(for: "Secret1", rounds: 10_000))
    #expect(!AppLockPassword.matches("secret1", record: record), "capitals count")
    #expect(!AppLockPassword.matches("Secret", record: record))
    #expect(!AppLockPassword.matches("Secret1 ", record: record), "a space at the end is a different password")
    #expect(!AppLockPassword.matches("", record: record))
}

@Test func theSameWordsAreTheSamePasswordHoweverTheAccentIsTyped() throws {
    let composed = "caf\u{00E9}!"                    // é as one character
    let decomposed = "cafe\u{0301}!"                 // e, then an accent
    let record = try #require(AppLockPassword.makeRecord(for: composed, rounds: 10_000))
    #expect(AppLockPassword.matches(decomposed, record: record))
}

@Test func twoRecordsForTheSamePasswordDifferBecauseOfTheirSalt() throws {
    let first = try #require(AppLockPassword.makeRecord(for: "same-words", rounds: 10_000))
    let second = try #require(AppLockPassword.makeRecord(for: "same-words", rounds: 10_000))
    #expect(first.salt != second.salt && first.hash != second.hash)
}

@Test func aDamagedRecordIsNotValidAndNeverMatchesOrFreezesTheIsland() throws {
    let good = try #require(AppLockPassword.makeRecord(for: "abcd", rounds: 10_000))
    var shortHash = good
    shortHash.hash = Data(good.hash.prefix(5))
    var hugeRounds = good
    hugeRounds.rounds = Int.max / 2                  // would take forever if it were tried
    var noSalt = good
    noSalt.salt = Data()
    var newerVersion = good
    newerVersion.version = 2
    for broken in [shortHash, hugeRounds, noSalt, newerVersion] {
        #expect(!broken.isValid)
        let started = Date()
        #expect(!AppLockPassword.matches("abcd", record: broken))
        #expect(Date().timeIntervalSince(started) < 1, "a damaged record must be refused at once, not computed")
    }
}

@Test func theRealRoundCountIsInsideTheRangeTheCheckAccepts() throws {
    #expect(AppLockPassword.roundsRange.contains(AppLockPassword.rounds))
    let record = try #require(AppLockPassword.makeRecord(for: "abcd"))
    #expect(record.rounds == AppLockPassword.rounds && record.isValid)
}

@Test func aNewPasswordNeedsFourCharactersAndTheSameTwice() {
    #expect(AppLockPassword.problem(newPassword: "abc", repeated: "abc") == .tooShort)
    #expect(AppLockPassword.problem(newPassword: "", repeated: "") == .tooShort)
    #expect(AppLockPassword.problem(newPassword: "abcd", repeated: "abce") == .doesNotMatch)
    #expect(AppLockPassword.problem(newPassword: "abcd", repeated: "abcd") == nil)
    #expect(AppLockPassword.problem(newPassword: "😀😀😀😀", repeated: "😀😀😀😀") == nil, "length is in characters, not bytes")
}

// MARK: When a locked app asks again

private let t0 = Date(timeIntervalSince1970: 1_000_000)

/// `#expect` cannot call a mutating method, so the question is asked through this.
private func ask(_ policy: inout AppLockPolicy, _ pid: Int32, _ now: Date) -> Bool { policy.comesToFront(pid: pid, now: now) }

@Test func anAppThatWasNotOpenedYetAsksForThePassword() {
    var policy = AppLockPolicy(relock: .everyTime)
    #expect(ask(&policy, 10, t0))
}

@Test func anAppOpenedWithThePasswordDoesNotAskWhileItIsInUse() {
    var policy = AppLockPolicy(relock: .everyTime)
    policy.opened(pid: 10)
    #expect(!ask(&policy, 10, t0))
    #expect(!ask(&policy, 10, t0.addingTimeInterval(3600)), "still in front, so still in use")
}

@Test func everyTimeAsksAgainAsSoonAsThePersonCameBack() {
    var policy = AppLockPolicy(relock: .everyTime)
    policy.opened(pid: 10)
    policy.leftFront(pid: 10, at: t0)
    #expect(ask(&policy, 10, t0), "even at the same moment")
}

@Test func aTimedChoiceAsksOnlyAfterThatLongAway() {
    var policy = AppLockPolicy(relock: .fiveMinutes)
    policy.opened(pid: 10)
    policy.leftFront(pid: 10, at: t0)
    #expect(!ask(&policy, 10, t0.addingTimeInterval(299)))
    policy.leftFront(pid: 10, at: t0.addingTimeInterval(299))      // away again, counted from now
    #expect(!ask(&policy, 10, t0.addingTimeInterval(299 + 299)))
    policy.leftFront(pid: 10, at: t0)
    #expect(ask(&policy, 10, t0.addingTimeInterval(300)))
}

@Test func afterItAskedAgainItStaysAskingUntilTheyOpenItAgain() {
    var policy = AppLockPolicy(relock: .oneMinute)
    policy.opened(pid: 10)
    policy.leftFront(pid: 10, at: t0)
    #expect(ask(&policy, 10, t0.addingTimeInterval(61)))
    #expect(ask(&policy, 10, t0.addingTimeInterval(62)), "not opened yet, so it asks again")
    policy.opened(pid: 10)
    #expect(!ask(&policy, 10, t0.addingTimeInterval(63)))
}

@Test func aClockThatWentBackwardsAsksInsteadOfStayingOpen() {
    var policy = AppLockPolicy(relock: .fifteenMinutes)
    policy.opened(pid: 10)
    policy.leftFront(pid: 10, at: t0)
    #expect(ask(&policy, 10, t0.addingTimeInterval(-3600)))
}

@Test func onlyAfterTheAppQuitsNeverAsksAgainByTime() {
    var policy = AppLockPolicy(relock: .whenAppQuits)
    policy.opened(pid: 10)
    policy.leftFront(pid: 10, at: t0)
    #expect(!ask(&policy, 10, t0.addingTimeInterval(86_400 * 30)))
    policy.quit(pid: 10)
    #expect(ask(&policy, 10, t0), "a new run of the app is a new app")
}

@Test func leavingAnAppThatWasNeverOpenedStartsNoSession() {
    var policy = AppLockPolicy(relock: .whenAppQuits)
    policy.leftFront(pid: 10, at: t0)
    #expect(ask(&policy, 10, t0), "an app that never got in must not be let in by being left")
}

@Test func forgettingEverythingMakesEveryAppAskAgain() {
    var policy = AppLockPolicy(relock: .whenAppQuits)
    policy.opened(pid: 10)
    policy.opened(pid: 11)
    policy.forgetAll()
    #expect(ask(&policy, 10, t0) && ask(&policy, 11, t0))
}

@Test func eachAppIsKeptTrackOfOnItsOwn() {
    var policy = AppLockPolicy(relock: .everyTime)
    policy.opened(pid: 10)
    #expect(ask(&policy, 11, t0), "another app is not let in because this one was")
    #expect(!ask(&policy, 10, t0))
}

@Test func everyRelockChoiceHasANameAndTheChoicesGrowInTime() {
    let times = AppLockRelock.allCases.compactMap(\.seconds)
    #expect(times == times.sorted() && times.count == AppLockRelock.allCases.count - 1)
    #expect(Set(AppLockRelock.allCases.map(\.title)).count == AppLockRelock.allCases.count)
    #expect(AppLockRelock.whenAppQuits.seconds == nil)
}

// MARK: What cannot be locked

@Test func islandAndTheAppsTheMacNeedsCannotBeLocked() {
    #expect(!AppLockRules.canLock("com.apple.finder", island: "com.example.Island"))
    #expect(!AppLockRules.canLock("com.example.Island", island: "com.example.Island"))
    #expect(!AppLockRules.canLock("", island: nil))
    #expect(AppLockRules.canLock("com.tinyspeck.slackmacgap", island: "com.example.Island"))
}

// MARK: Wrong tries

@Test func fiveWrongTriesAreFreeAndThenThePersonMustWait() {
    var attempts = AppLockAttempts()
    for _ in 0..<(AppLockAttempts.freeTries - 1) {
        attempts.failed(now: t0)
        #expect(attempts.wait(now: t0) == 0)
    }
    attempts.failed(now: t0)
    #expect(attempts.wait(now: t0) == 5)
    #expect(attempts.wait(now: t0.addingTimeInterval(5)) == 0)
}

@Test func theWaitGrowsWithEachFurtherWrongTryButStopsGrowing() {
    var attempts = AppLockAttempts()
    var waits: [TimeInterval] = []
    for _ in 0..<12 {
        attempts.failed(now: t0)
        waits.append(attempts.wait(now: t0))
    }
    #expect(Array(waits[4...8]) == [5, 10, 20, 40, 80])
    #expect(waits.max() == 80, "a wait that kept doubling could keep a person out for good")
}

@Test func aRightPasswordClearsTheWrongTries() {
    var attempts = AppLockAttempts()
    for _ in 0..<7 { attempts.failed(now: t0) }
    attempts.succeeded()
    #expect(attempts.wait(now: t0) == 0)
    attempts.failed(now: t0)
    #expect(attempts.wait(now: t0) == 0, "counting starts again from none")
}

// MARK: Settings

@Test func appLockIsOffAndGuardsNothingUntilTheUserSetsItUp() throws {
    let settings = Settings()
    #expect(!settings.appLockEnabled && settings.appLockApps.isEmpty)
    #expect(settings.appLockRelockChoice == .everyTime && settings.appLockTouchID)
}

@Test func anOldSettingsFileWithoutAppLockKeysKeepsEverythingAndLocksNothing() throws {
    let url = makeTempDirectory().appendingPathComponent("settings.json")
    try #"{"focusMinutes": 50, "trackpadEnabled": false}"#.write(to: url, atomically: true, encoding: .utf8)
    let settings = FileStore(url: url, defaultValue: Settings()).load()
    #expect(settings.focusMinutes == 50 && settings.trackpadEnabled == false)
    #expect(!settings.appLockEnabled && settings.appLockApps.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))
}

@Test func appLockSettingsRoundTripThroughSaveAndLoad() throws {
    let url = makeTempDirectory().appendingPathComponent("settings.json")
    let store = FileStore(url: url, defaultValue: Settings())
    var settings = Settings()
    settings.appLockEnabled = true
    settings.appLockApps = ["com.example.One", "com.example.Two"]
    settings.appLockNames = ["com.example.One": "One"]
    settings.appLockRelock = AppLockRelock.fiveMinutes.rawValue
    settings.appLockTouchID = false
    try store.save(settings)
    let loaded = store.load()
    #expect(loaded == settings)
    #expect(loaded.appLockRelockChoice == .fiveMinutes)
}

@Test func anUnknownRelockNameAsksEveryTimeWhichIsTheSafeWayRound() {
    var settings = Settings()
    settings.appLockRelock = "someFutureChoice"
    #expect(settings.appLockRelockChoice == .everyTime)
}

// MARK: Which screens the cover goes over

private let screenA = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let screenB = CGRect(x: 1440, y: 0, width: 1440, height: 900)

@Test func theCoverGoesOnlyOverTheScreenTheAppsWindowIsOn() {
    let plan = AppLockCoverage.plan(windows: [CGRect(x: 100, y: 100, width: 800, height: 600)], screens: [screenA, screenB])
    #expect(plan == AppLockCoverPlan(covered: [screenA], card: screenA))
    let other = AppLockCoverage.plan(windows: [CGRect(x: 1700, y: 100, width: 600, height: 400)], screens: [screenA, screenB])
    #expect(other == AppLockCoverPlan(covered: [screenB], card: screenB))
}

@Test func aWindowAcrossTwoScreensCoversBothAndTheBoxGoesWhereMostOfItIs() {
    let across = CGRect(x: 1200, y: 100, width: 700, height: 500)             // 240 wide on A, 460 wide on B
    let plan = AppLockCoverage.plan(windows: [across], screens: [screenA, screenB])
    #expect(plan?.covered == [screenA, screenB] && plan?.card == screenB)
}

@Test func aWindowThatOnlyTouchesTheEdgeOfAScreenDoesNotCountAsBeingOnIt() {
    let plan = AppLockCoverage.plan(windows: [CGRect(x: 1420, y: 100, width: 100, height: 500)], screens: [screenA, screenB])
    #expect(plan?.covered == [screenB], "only 20 points of it reach screen A")
}

@Test func withNoWindowsFoundTheCoverGoesOverEveryScreenWithTheBoxOnTheFirst() {
    #expect(AppLockCoverage.plan(windows: [], screens: [screenA, screenB]) == AppLockCoverPlan(covered: [screenA, screenB], card: screenA))
    let faraway = CGRect(x: 9000, y: 9000, width: 500, height: 500)           // on no screen at all
    #expect(AppLockCoverage.plan(windows: [faraway], screens: [screenA, screenB])?.covered == [screenA, screenB])
}

@Test func withNoScreensThereIsNothingToCover() {
    #expect(AppLockCoverage.plan(windows: [CGRect(x: 0, y: 0, width: 500, height: 500)], screens: []) == nil)
}


// MARK: Each app and website has its own time

@Test func aDelayIsKeptAsSecondsAndAnythingUnreadableAsksEveryTime() {
    #expect(AppLockDelay.standard.stored == 60 && AppLockDelay.standard.seconds == 60)
    #expect(AppLockDelay.everyTime.seconds == 0 && AppLockDelay.untilQuit.seconds == nil)
    #expect(AppLockDelay(stored: 0) == .everyTime && AppLockDelay(stored: -1) == .untilQuit)
    #expect(AppLockDelay(stored: -5) == .everyTime, "a damaged value asks, the safe way round")
    #expect(AppLockDelay(stored: 99_999_999).seconds == TimeInterval(AppLockDelay.longestMinutes * 60), "more than a day is a day")
    #expect(AppLockDelay.minutes(0) == .minutes(1) && AppLockDelay.minutes(5).stored == 300 && AppLockDelay.minutes(100_000).wholeMinutes == AppLockDelay.longestMinutes)
}

@Test func theOlderOneForAllChoicesBecomeDelays() {
    #expect(AppLockDelay(.everyTime) == .everyTime && AppLockDelay(.oneMinute) == .minutes(1) && AppLockDelay(.fifteenMinutes) == .minutes(15))
    #expect(AppLockDelay(.whenAppQuits) == .untilQuit)
}

@Test func everyDelayHasAReadableNameAndThePresetsGrowInTime() {
    #expect(AppLockDelay.everyTime.title() == "Every time" && AppLockDelay.minutes(1).title() == "After 1 minute away")
    #expect(AppLockDelay.minutes(5).title() == "After 5 minutes away" && AppLockDelay.minutes(60).title() == "After 1 hour away" && AppLockDelay.minutes(120).title() == "After 2 hours away")
    #expect(AppLockDelay.untilQuit.title() == "Only after the app quits" && AppLockDelay.untilQuit.title(site: true) == "Until Island quits")
    #expect(AppLockDelay.minutes(1).shortTitle == "1 min" && AppLockDelay.minutes(90).shortTitle == "90 min" && AppLockDelay.minutes(120).shortTitle == "2 hours")
    #expect(Set(AppLockDelay.presets.map { $0.title() }).count == AppLockDelay.presets.count)
    let times = AppLockDelay.presets.compactMap(\.seconds)
    #expect(times == times.sorted() && times.count == AppLockDelay.presets.count - 1)
}

private func ask(_ sessions: inout AppLockSessions<String>, _ key: String, _ delay: AppLockDelay, _ now: Date) -> Bool {
    sessions.comesToFront(key, delay: delay, now: now)
}

@Test func eachEntryKeepsItsOwnClock() {
    var sessions = AppLockSessions<String>()
    sessions.opened("a")
    sessions.opened("b")
    sessions.leftFront("a", at: t0)
    sessions.leftFront("b", at: t0)
    let later = t0.addingTimeInterval(120)
    #expect(!ask(&sessions, "a", .minutes(5), later), "five minutes: two have not gone by")
    #expect(ask(&sessions, "b", .minutes(1), later), "one minute: they have, so it asks")
    #expect(ask(&sessions, "b", .minutes(1), later), "and keeps asking until it is opened")
}

@Test func aSessionPeekDoesNotChangeAnything() {
    var sessions = AppLockSessions<String>()
    #expect(!sessions.isOpen("a", delay: .minutes(1), now: t0), "never opened")
    sessions.opened("a")
    #expect(sessions.isOpen("a", delay: .everyTime, now: t0), "in front and opened")
    sessions.leftFront("a", at: t0)
    #expect(sessions.isOpen("a", delay: .minutes(1), now: t0.addingTimeInterval(30)))
    #expect(!sessions.isOpen("a", delay: .minutes(1), now: t0.addingTimeInterval(61)))
    #expect(!sessions.isOpen("a", delay: .everyTime, now: t0))
    #expect(sessions.isOpen("a", delay: .untilQuit, now: t0.addingTimeInterval(1_000_000)))
    #expect(!sessions.isOpen("a", delay: .minutes(1), now: t0.addingTimeInterval(-10)), "a clock that went back asks")
    sessions.forgetAll()
    #expect(!sessions.isOpen("a", delay: .untilQuit, now: t0))
}

@Test func anAppWithItsOwnDelayAsksByThatDelayWhateverThePolicyDefaultsTo() {
    var policy = AppLockPolicy(relock: .everyTime)
    policy.opened(pid: 10)
    policy.leftFront(pid: 10, at: t0)
    let soon = policy.comesToFront(pid: 10, delay: .minutes(1), now: t0.addingTimeInterval(30))
    #expect(!soon)
    policy.leftFront(pid: 10, at: t0)
    let late = policy.comesToFront(pid: 10, delay: .minutes(1), now: t0.addingTimeInterval(90))
    #expect(late)
}

// MARK: Websites

@Test func aTypedAddressBecomesTheHostItLocks() {
    #expect(AppLockSites.host(from: "web.whatsapp.com") == "web.whatsapp.com")
    #expect(AppLockSites.host(from: "  HTTPS://Web.WhatsApp.com/chat?x=1#y ") == "web.whatsapp.com")
    #expect(AppLockSites.host(from: "www.example.com/path") == "example.com", "www is not part of the name")
    #expect(AppLockSites.host(from: "example.com.") == "example.com")
    #expect(AppLockSites.host(from: "localhost:3000") == "localhost")
    #expect(AppLockSites.host(from: "127.0.0.1:8080/a") == "127.0.0.1")
    for bad in ["", "   ", "whatsapp", "two words.com", "bad_host.com", "a..b.com", "-x.com", "https://", "javascript:alert(1)"] {
        #expect(AppLockSites.host(from: bad) == nil, "\(bad)")
    }
}

@Test func anEntryCoversItsHostAndEveryHostUnderIt() {
    let entries = ["whatsapp.com", "web.whatsapp.com", "bank.example"]
    func entry(_ text: String) -> String? { AppLockSites.entry(for: URL(string: text), in: entries) }
    #expect(entry("https://web.whatsapp.com/") == "web.whatsapp.com", "the most specific entry wins")
    #expect(entry("https://whatsapp.com/") == "whatsapp.com" && entry("https://faq.whatsapp.com/x") == "whatsapp.com")
    #expect(entry("http://www.whatsapp.com") == "whatsapp.com")
    #expect(entry("https://notwhatsapp.com/") == nil, "a longer name that merely ends the same is another site")
    #expect(entry("https://example.com/") == nil && entry("https://bank.example.evil.com/") == nil)
    #expect(entry("about:blank") == nil && entry("file:///whatsapp.com") == nil && entry("ftp://whatsapp.com") == nil)
    #expect(AppLockSites.entry(for: nil, in: entries) == nil && AppLockSites.entry(for: URL(string: "https://whatsapp.com"), in: []) == nil)
}

// MARK: Settings

@Test func eachEntrysDelayIsReadFromTheSettingsWithTheRightFallbacks() {
    var settings = Settings()
    settings.appLockRelock = AppLockRelock.fiveMinutes.rawValue
    #expect(settings.appLockDelay(forApp: "com.x") == .minutes(5), "an app locked before each had its own keeps what it had")
    #expect(settings.appLockDelay(forSite: "a.com") == .minutes(1), "a website with none asks after a minute")
    settings.appLockDelays["com.x"] = 0
    settings.appLockSiteDelays["a.com"] = -1
    #expect(settings.appLockDelay(forApp: "com.x") == .everyTime && settings.appLockDelay(forSite: "a.com") == .untilQuit)
}

@Test func theWebsitesAndDelaysSurviveSavingAndAnOlderFileStillLoads() throws {
    var settings = Settings()
    settings.appLockSites = ["web.whatsapp.com"]
    settings.appLockDelays = ["com.apple.mail": 300]
    settings.appLockSiteDelays = ["web.whatsapp.com": 900]
    let loaded = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
    #expect(loaded.appLockSites == ["web.whatsapp.com"] && loaded.appLockDelays == ["com.apple.mail": 300] && loaded.appLockSiteDelays == ["web.whatsapp.com": 900])
    let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"appLockEnabled":true,"appLockApps":["com.apple.mail"],"appLockRelock":"oneMinute"}"#.utf8))
    #expect(old.appLockSites.isEmpty && old.appLockDelays.isEmpty && old.appLockDelay(forApp: "com.apple.mail") == .minutes(1))
}
