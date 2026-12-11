import AppKit
import Foundation
import Observation
import IslandCore

/// The GitHub tab: the connection, the form for a new pull request, and the person's own pull requests.
///
/// - Connecting takes a personal access token (pasted from GitHub's settings), checks it with GitHub, and keeps it in the
///   Island's secrets folder (see `FileTokenStore`). Nothing is read until the tab is first opened.
/// - A new pull request: choose a repository (any the account can push to), a base branch (the default is offered) and the
///   branch to merge, and Island shows how many commits and files it carries, fills in a title, and the repository's
///   pull request template as the description. Creating it gives the link to copy.
/// - A token GitHub stops accepting is forgotten and the connect screen comes back.
@Observable
@MainActor
final class GitHubController {
    enum Connection: Equatable {
        case disconnected
        /// A pasted token is being checked.
        case connecting
        case connected
    }

    enum Section: Hashable {
        case newPullRequest
        case mine
        case reviewRequests
        case search
    }

    enum Comparison: Equatable {
        case none
        case loading
        case ready(GitHubComparison)
        case failed(String)
    }

    /// Where sending a review stands.
    enum ReviewSubmission: Equatable {
        case idle
        case submitting(GitHubReviewEvent)
        /// Sent (and what was sent).
        case done(GitHubReviewEvent)
    }

    /// The files a pull request changes, as the review panel loads them when there is room to show them.
    enum ReviewFiles: Equatable {
        case idle
        case loading
        case loaded([GitHubChangedFile])
        case failed
    }

    /// The comments on the open pull request (the conversation and the ones on code), as the review panel loads them when there is
    /// room to show them.
    enum ReviewComments: Equatable {
        case idle
        case loading
        case loaded([GitHubDiscussionItem])
        case failed
    }

    /// Where merging the open pull request stands.
    enum Merge: Equatable {
        case idle
        case merging
        /// Merged (and how).
        case done(GitHubMergeMethod)
    }

    enum Creation: Equatable {
        case idle
        case creating
        case created(GitHubPullRequest)
    }

    struct Message: Equatable {
        var text: String
        var isError: Bool
        /// A button that goes with the message (such as authorising a token for single sign-on).
        var action: Action?

        struct Action: Equatable {
            var title: String
            var url: URL
        }
    }

    var section: Section = .newPullRequest
    private(set) var connection: Connection = .disconnected
    private(set) var account: GitHubAccount?
    private(set) var message: Message?
    /// True once Island has looked for a saved token, so the view shows neither screen until it knows which one is right.
    private(set) var isReady = false

    // The new pull request
    private(set) var repos: [GitHubRepo] = []
    private(set) var reposLoaded = false
    private(set) var reposLoading = false
    private(set) var repo: GitHubRepo?
    private(set) var branches: [GitHubBranch] = []
    private(set) var branchesLoading = false
    /// The branch list could not be loaded and there is none to show: the picker says so and offers another try.
    private(set) var branchesFailed = false
    /// How many branches the lists open with: the ones pushed to most recently. Any other is found by searching.
    static let recentBranchLimit = 20
    /// What a search of the branches found, and what was searched for (lower case, trimmed): the picker shows these beside the
    /// recent branches while that is what is typed.
    private(set) var branchSearchQuery = ""
    private(set) var branchSearchResults: [GitHubBranch] = []
    /// A search is waiting for the typing to pause, or is under way.
    private(set) var branchSearching = false
    private(set) var branchSearchFailed = false
    private(set) var base: String?
    private(set) var head: String?
    private(set) var title = ""
    private(set) var body = ""
    var isDraft = false
    private(set) var comparison: Comparison = .none
    /// The pull request that already exists for the chosen branches, when creating one was refused for that reason.
    private(set) var existingPullRequest: GitHubPullRequest?
    private(set) var creation: Creation = .idle
    /// Whether a lookup of a typed repository or branch is under way.
    private(set) var isLookingUp = false

    // The person's pull requests
    private(set) var myPullRequests: [GitHubPullRequest] = []
    private(set) var reviewRequests: [GitHubPullRequest] = []
    private(set) var listsLoaded = false
    private(set) var listsLoading = false

    // Searching one repository's pull requests (its repository is chosen separately from the New PR form's)
    private(set) var searchRepo: GitHubRepo?
    /// Search only the open ones, or every one (closed and merged too).
    var searchOpenOnly = true
    private(set) var searchResults: [GitHubPullRequest] = []
    private(set) var isSearching = false
    /// True once a search has answered for the current repository.
    private(set) var searchLoaded = false
    @ObservationIgnored private var searchGeneration = 0

    // Reviewing a pull request (usually someone else's)
    private(set) var reviewTarget: GitHubPullRequest?
    private(set) var reviewDetails: GitHubPullRequestDetails?
    private(set) var isLoadingReview = false
    private(set) var reviewFiles: ReviewFiles = .idle
    /// What the person has written to go with the review (required to request changes).
    var reviewComment = ""
    private(set) var reviewSubmission: ReviewSubmission = .idle
    private(set) var reviewComments: ReviewComments = .idle
    private(set) var merge: Merge = .idle
    /// How the person chose to merge. Every pull request opens on a plain merge commit.
    var mergeMethod: GitHubMergeMethod = .merge
    /// The action pressed once and waiting for the second press that sends it. It lapses by itself.
    private(set) var confirming: GitHubReviewEvent?
    /// Merge, pressed once and waiting for the second press. It lapses by itself, like `confirming`.
    private(set) var confirmingMerge = false
    @ObservationIgnored private var reviewGeneration = 0
    @ObservationIgnored private var confirmationGeneration = 0
    @ObservationIgnored private let confirmationSeconds: TimeInterval
    /// How long the typing must pause before the branches are searched on GitHub.
    @ObservationIgnored private let branchSearchDelay: TimeInterval
    @ObservationIgnored private var branchSearchTask: Task<Void, Never>?
    /// Bumped by every change to what is typed, and when the search ends, so an answer to an earlier search is ignored.
    @ObservationIgnored private var branchSearchGeneration = 0

    /// The pull request whose link was just copied (the button says "Copied" for a moment).
    private(set) var copiedID: String?

    @ObservationIgnored private let api: GitHubAPI
    @ObservationIgnored private let tokens: TokenStoring
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let writeToClipboard: (String) -> Void
    @ObservationIgnored private let refreshInterval: TimeInterval
    @ObservationIgnored private let copiedSeconds: TimeInterval
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var tokenLoaded = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pausedUntil = Date.distantPast
    @ObservationIgnored private var titleEdited = false
    @ObservationIgnored private var bodyEdited = false
    /// Bumped whenever the repository or either branch changes, so a late answer about an earlier choice is ignored.
    @ObservationIgnored private var choiceGeneration = 0
    @ObservationIgnored private var copiedGeneration = 0

    init(
        api: GitHubAPI = URLSessionGitHubAPI(), tokens: TokenStoring,
        now: @escaping () -> Date = Date.init, refreshInterval: TimeInterval = 120, copiedSeconds: TimeInterval = 1.5,
        confirmationSeconds: TimeInterval = 4, branchSearchDelay: TimeInterval = 1,
        writeToClipboard: @escaping (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        self.api = api
        self.tokens = tokens
        self.now = now
        self.refreshInterval = refreshInterval
        self.copiedSeconds = copiedSeconds
        self.confirmationSeconds = confirmationSeconds
        self.branchSearchDelay = branchSearchDelay
        self.writeToClipboard = writeToClipboard
    }

    // MARK: What the form offers

    /// Repositories a pull request can start from, matching what was typed, the most recently pushed first.
    func pickableRepos(matching query: String) -> [GitHubRepo] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return repos.filter { $0.canTakePullRequests && (needle.isEmpty || $0.fullName.lowercased().contains(needle)) }
    }

    /// Branches matching what was typed. The base branch is left out of the "merge from" list (it cannot merge into
    /// itself). The default branch comes first, then the rest alphabetically; with `recentFirst` (the "merge from" list, where
    /// the branch you want is the one you just pushed) the most recently pushed come first instead, newest at the top.
    func branches(matching query: String, excludingBase: Bool, recentFirst: Bool = false) -> [GitHubBranch] {
        let needle = Self.normalized(query)
        let defaultName = repo?.defaultBranch
        // The recent branches, and (while that is what is typed) what GitHub found for it, without the same branch twice.
        var pool = branches
        if !needle.isEmpty, needle == branchSearchQuery {
            pool += branchSearchResults.filter { found in !branches.contains { $0.name == found.name } }
        }
        return pool
            .filter { (!excludingBase || $0.name != base) && (needle.isEmpty || $0.name.lowercased().contains(needle)) }
            .sorted { lhs, rhs in
                if recentFirst {
                    switch (lhs.lastPushed, rhs.lastPushed) {
                    case let (left?, right?) where left != right: return left > right
                    case (.some, nil): return true
                    case (nil, .some): return false
                    default: break
                    }
                } else if (lhs.name == defaultName) != (rhs.name == defaultName) {
                    return lhs.name == defaultName
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether Create can be pressed: a repository, two different branches, a title, and nothing under way.
    var canCreate: Bool {
        guard connection == .connected, repo != nil, let base, let head, base != head, !trimmedTitle.isEmpty, creation != .creating else {
            return false
        }
        if case .ready(let comparison) = comparison { return comparison.hasChanges }
        if case .loading = comparison { return false }
        return true
    }

    // MARK: Opening and closing the tab

    /// The tab is on screen: look for a saved token, check who it is, and load what the current section shows.
    func start() async {
        loadTokenIfNeeded()
        guard connection == .connected else { return }
        scheduleTimer()
        if account == nil { await refreshAccount() }
        guard connection == .connected else { return }
        await loadForCurrentSection()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Loads what the section on screen needs (the repositories for a new pull request, the lists for the others).
    func loadForCurrentSection() async {
        switch section {
        case .newPullRequest:
            // The repositories to choose from, and the person's own pull requests (their counts show in the header).
            async let repositories: Void = loadRepos()
            async let pullRequests: Void = loadListsIfNeeded()
            _ = await (repositories, pullRequests)
        case .mine, .reviewRequests:
            await refreshLists()
        case .search:
            await loadRepos()
            // Searching starts in the repository the new pull request is for, if one was chosen.
            if searchRepo == nil, let repo { selectSearchRepo(repo) }
        }
    }

    // MARK: Connecting

    func connect(token pasted: String) async {
        let candidate = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, connection != .connecting else { return }
        connection = .connecting
        message = nil
        do {
            let who = try await api.account(token: candidate)
            guard tokens.save(candidate) else {
                connection = .disconnected
                message = Message(text: "Island couldn't save the token on this Mac, so it didn't connect.", isError: true)
                return
            }
            token = candidate
            tokenLoaded = true
            isReady = true
            account = who
            connection = .connected
            scheduleTimer()
            await loadForCurrentSection()
        } catch {
            connection = .disconnected
            message = connectMessage(for: error)
        }
    }

    /// Forgets the token and everything loaded with it.
    func disconnect() {
        stop()
        tokens.delete()
        token = nil
        tokenLoaded = true
        isReady = true
        reset()
        connection = .disconnected
    }

    func dismissMessage() { message = nil }

    // MARK: Choosing the repository and branches

    func loadRepos() async {
        guard connection == .connected, let token, !reposLoading, !reposLoaded, now() >= pausedUntil else { return }
        reposLoading = true
        defer { reposLoading = false }
        do {
            repos = try await api.repos(token: token)
            reposLoaded = true
        } catch is CancellationError {
        } catch {
            handle(error, doing: "load your repositories")
        }
    }

    func selectRepo(_ chosen: GitHubRepo) async {
        guard connection == .connected, let token else { return }
        choiceGeneration += 1
        let generation = choiceGeneration
        repo = chosen
        base = chosen.defaultBranch
        head = nil
        branches = []
        comparison = .none
        existingPullRequest = nil
        creation = .idle
        message = nil
        // A different repository starts a different pull request: whatever was typed or filled in belongs to the old one.
        title = ""
        body = ""
        titleEdited = false
        bodyEdited = false
        branchesLoading = true
        branchesFailed = false
        endBranchSearch()
        do {
            async let recent = api.recentBranches(token: token, chosen.reference, limit: Self.recentBranchLimit)
            async let template = api.pullRequestTemplate(token: token, chosen.reference)
            let (list, templateText) = try await (recent, template)
            guard generation == choiceGeneration else { return }
            branches = Self.withDefault(list, of: chosen)
            if !bodyEdited, body.isEmpty, let templateText { body = templateText }
        } catch is CancellationError {
        } catch {
            if generation == choiceGeneration {
                branchesFailed = true
                handle(error, doing: "load that repository's branches")
            }
        }
        if generation == choiceGeneration { branchesLoading = false }
    }

    /// Looks at GitHub again for the chosen repository's most recently pushed branches, so one pushed a moment ago is in the list
    /// (it is otherwise only loaded when the repository is chosen) and a load that failed gets another try. What is shown stays
    /// until the new list arrives, and a branch already chosen or typed in stays in it.
    func refreshBranches() async {
        guard connection == .connected, let token, let repo, !branchesLoading else { return }
        let generation = choiceGeneration
        branchesLoading = true
        do {
            let loaded = Self.withDefault(try await api.recentBranches(token: token, repo.reference, limit: Self.recentBranchLimit), of: repo)
            guard generation == choiceGeneration else { return }
            branches = keepingChosen(in: loaded)
            branchesFailed = false
        } catch is CancellationError {
        } catch {
            if generation == choiceGeneration {
                branchesFailed = branches.isEmpty
                handle(error, doing: "refresh the branches")
            }
        }
        if generation == choiceGeneration { branchesLoading = false }
    }

    /// The default branch is always offered (it is what a pull request usually goes into), recent or not.
    private static func withDefault(_ list: [GitHubBranch], of repo: GitHubRepo) -> [GitHubBranch] {
        guard !repo.defaultBranch.isEmpty, !list.contains(where: { $0.name == repo.defaultBranch }) else { return list }
        return list + [GitHubBranch(name: repo.defaultBranch)]
    }

    /// The new list, plus the branches chosen for this pull request if the new list lacks them (one found by searching or typed
    /// in, which is not among the recent ones).
    private func keepingChosen(in loaded: [GitHubBranch]) -> [GitHubBranch] {
        var result = loaded
        for name in [head, base].compactMap({ $0 }) where !result.contains(where: { $0.name == name }) {
            if let known = branches.first(where: { $0.name == name }) { result.append(known) }
        }
        return result
    }

    // MARK: Searching the branches

    /// What is typed in a branch picker, as the search wants it: trimmed, and in lower case (GitHub does not mind capitals).
    private static func normalized(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// The search box of a branch list changed. The recent branches are filtered at once; for the rest, GitHub is asked for the
    /// branches whose names contain the text, once the typing has paused for `branchSearchDelay` (a second), so every branch is
    /// reachable without loading them all. Typing on cancels the wait.
    func branchQueryChanged(_ text: String) {
        let query = Self.normalized(text)
        branchSearchTask?.cancel()
        branchSearchTask = nil
        branchSearchGeneration += 1
        guard !query.isEmpty else {
            clearBranchSearch()
            return
        }
        if query == branchSearchQuery, !branchSearchFailed {
            branchSearching = false                  // GitHub already answered for exactly this
            return
        }
        branchSearching = true
        branchSearchFailed = false
        let generation = branchSearchGeneration
        let delay = branchSearchDelay
        branchSearchTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.searchBranches(query, generation: generation)
        }
    }

    /// The branch list was closed: no search is waiting, and none of its results are kept.
    func endBranchSearch() {
        branchSearchTask?.cancel()
        branchSearchTask = nil
        branchSearchGeneration += 1
        clearBranchSearch()
    }

    private func clearBranchSearch() {
        branchSearchQuery = ""
        branchSearchResults = []
        branchSearching = false
        branchSearchFailed = false
    }

    private func searchBranches(_ query: String, generation: Int) async {
        guard connection == .connected, let token, let repo, generation == branchSearchGeneration else { return }
        let repoGeneration = choiceGeneration
        do {
            let found = try await api.searchBranches(token: token, repo.reference, matching: query)
            guard generation == branchSearchGeneration, repoGeneration == choiceGeneration else { return }
            branchSearchQuery = query
            branchSearchResults = found
            branchSearching = false
        } catch is CancellationError {
        } catch {
            guard generation == branchSearchGeneration, repoGeneration == choiceGeneration else { return }
            branchSearchFailed = true
            branchSearching = false
            handle(error, doing: "search the branches")
        }
    }

    /// A repository typed or pasted in as `owner/name` or a link: looked up, and chosen if a pull request can start there.
    func selectRepo(typed text: String) async {
        guard connection == .connected, let token, let reference = GitHubRepoRef.parse(text) else {
            message = Message(text: "Type a repository as owner/name, or paste its link.", isError: true)
            return
        }
        isLookingUp = true
        defer { isLookingUp = false }
        do {
            let found = try await api.repo(token: token, reference)
            guard found.canTakePullRequests else {
                message = Message(text: Self.cannotTakePullRequests(found), isError: true)
                return
            }
            if !repos.contains(where: { $0.id == found.id }) { repos.insert(found, at: 0) }
            await selectRepo(found)
        } catch {
            handle(error, doing: "look up \(reference.fullName)", notFound: "GitHub can't find \(reference.fullName), or your token can't see it.")
        }
    }

    /// Why a pull request cannot start from this repository.
    private static func cannotTakePullRequests(_ repo: GitHubRepo) -> String {
        if repo.isArchived { return "\(repo.fullName) is archived, so it can't take pull requests." }
        if repo.canPush == false {
            return "You don't have write access to \(repo.fullName), so a pull request can't start from one of its branches."
        }
        return "\(repo.fullName) isn't taking pull requests."
    }

    /// Back to the beginning: no repository, no branches, nothing typed.
    func resetForm() {
        choiceGeneration += 1
        repo = nil
        base = nil
        head = nil
        branches = []
        branchesLoading = false
        branchesFailed = false
        endBranchSearch()
        title = ""
        body = ""
        titleEdited = false
        bodyEdited = false
        isDraft = false
        comparison = .none
        existingPullRequest = nil
        creation = .idle
        message = nil
    }

    func selectBase(_ name: String) async {
        guard base != name else { return }
        base = name
        adoptSearched(name)
        await choiceChanged()
    }

    func selectHead(_ name: String) async {
        guard head != name else { return }
        head = name
        adoptSearched(name)
        await choiceChanged()
    }

    /// A branch found by searching, once chosen, joins the list, so it is there (and marked) when the list is opened again.
    private func adoptSearched(_ name: String) {
        guard !branches.contains(where: { $0.name == name }), let found = branchSearchResults.first(where: { $0.name == name }) else { return }
        branches.append(found)
    }

    /// A branch typed in that the list did not show (a repository can have more branches than are listed): checked with
    /// GitHub, and chosen if it exists.
    func useTypedBranch(_ text: String, asHead: Bool) async {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connection == .connected, let token, let repo, !name.isEmpty else { return }
        isLookingUp = true
        defer { isLookingUp = false }
        do {
            let found = try await api.branch(token: token, repo.reference, name: name)
            if !branches.contains(where: { $0.name == found.name }) { branches.append(found) }
            if asHead { await selectHead(found.name) } else { await selectBase(found.name) }
        } catch {
            handle(error, doing: "look up that branch", notFound: "There's no branch called “\(name)” in \(repo.fullName).")
        }
    }

    /// The title typed by the person: from now on it is theirs, and picking another branch no longer replaces it.
    func setTitle(_ text: String) {
        title = text
        titleEdited = !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func setBody(_ text: String) {
        body = text
        bodyEdited = !text.isEmpty
    }

    // MARK: Creating

    /// Opens the pull request. On success its link is ready to copy.
    func createPullRequest() async {
        guard canCreate, let token, let repo, let base, let head else { return }
        creation = .creating
        message = nil
        existingPullRequest = nil
        do {
            let created = try await api.createPullRequest(
                token: token, repo.reference, title: trimmedTitle, head: head, base: base, body: body, draft: isDraft)
            creation = .created(created)
            await refreshLists()   // it now shows under My PRs
        } catch GitHubError.validation(let reason) where reason.lowercased().contains("already exists") {
            creation = .idle
            existingPullRequest = try? await api.openPullRequest(token: token, repo.reference, head: head, base: base)
            message = Message(
                text: existingPullRequest == nil
                    ? "A pull request for this branch already exists."
                    : "A pull request from \(head) into \(base) already exists (#\(existingPullRequest?.number ?? 0)). Its link is below.",
                isError: false)
        } catch {
            creation = .idle
            handle(error, doing: "create the pull request")
        }
    }

    /// After a pull request was created: back to an empty form for the same repository.
    func startAnother() {
        creation = .idle
        head = nil
        title = ""
        body = ""
        titleEdited = false
        bodyEdited = false
        isDraft = false
        comparison = .none
        existingPullRequest = nil
        message = nil
        choiceGeneration += 1
    }

    // MARK: Reviewing a pull request

    /// The pull request as the review panel knows it: fresh from GitHub once it has loaded, else as it was in the list.
    var reviewedPullRequest: GitHubPullRequest? { reviewDetails?.pullRequest ?? reviewTarget }

    var isOwnPullRequest: Bool {
        guard let author = reviewedPullRequest?.authorLogin, let me = account?.login else { return false }
        return author.lowercased() == me.lowercased()
    }

    /// Why approving or asking for changes is not possible here, if it is not (a comment always is).
    var reviewBlockReason: String? {
        guard let pull = reviewedPullRequest else { return nil }
        if isOwnPullRequest { return "You can't approve or request changes on your own pull request. You can still comment." }
        switch pull.state {
        case .open: return nil
        case .merged: return "This pull request is already merged, so it can't be approved or sent back."
        case .closed: return "This pull request is closed, so it can't be approved or sent back."
        }
    }

    /// The person's own standing on the pull request: their latest approval, request for changes or dismissal.
    var myStanding: GitHubReview? {
        account.flatMap { reviewDetails?.standing(of: $0.login) }
    }

    /// Whether `event` can be sent now: nothing in flight, a comment where one is needed, and (for approving or asking
    /// for changes) a pull request that can take it.
    func canSubmit(_ event: GitHubReviewEvent) -> Bool {
        guard connection == .connected, reviewTarget != nil else { return false }
        if case .submitting = reviewSubmission { return false }
        if event.needsComment, reviewComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if event != .comment, reviewBlockReason != nil { return false }
        return true
    }

    /// Opens the review panel for a pull request and loads what it shows.
    func openReview(_ pullRequest: GitHubPullRequest) async {
        reviewGeneration += 1
        let generation = reviewGeneration
        reviewTarget = pullRequest
        reviewDetails = nil
        reviewFiles = .idle
        reviewComments = .idle
        reviewComment = ""
        reviewSubmission = .idle
        merge = .idle
        mergeMethod = .merge
        clearConfirmation()
        message = nil
        guard connection == .connected, let token else { return }
        isLoadingReview = true
        do {
            let loaded = try await api.pullRequestDetails(token: token, GitHubRepoRef(fullName: pullRequest.repoFullName), number: pullRequest.number)
            guard generation == reviewGeneration else { return }   // another pull request was opened (or the panel closed) since
            reviewDetails = loaded
        } catch is CancellationError {
        } catch {
            if generation == reviewGeneration { handle(error, doing: "load that pull request") }
        }
        if generation == reviewGeneration { isLoadingReview = false }
    }

    /// Loads the files the open pull request changes, once. The review panel asks when it is big enough to show them (Max and
    /// focus mode), so the small island never spends the requests; asking again while loading or loaded does nothing.
    func loadReviewFiles() async {
        guard connection == .connected, let token, let target = reviewTarget else { return }
        switch reviewFiles {
        case .loading, .loaded: return
        case .idle, .failed: break
        }
        let generation = reviewGeneration
        reviewFiles = .loading
        do {
            let files = try await api.pullRequestFiles(token: token, GitHubRepoRef(fullName: target.repoFullName), number: target.number)
            guard generation == reviewGeneration else { return }
            reviewFiles = .loaded(files)
        } catch is CancellationError {
            if generation == reviewGeneration { reviewFiles = .idle }      // the panel went small while it loaded: ask again when it grows
        } catch {
            guard generation == reviewGeneration else { return }
            reviewFiles = .failed
            handle(error, doing: "load the changed files")
        }
    }

    func closeReview() {
        reviewGeneration += 1
        reviewTarget = nil
        reviewDetails = nil
        reviewFiles = .idle
        reviewComments = .idle
        reviewComment = ""
        reviewSubmission = .idle
        merge = .idle
        isLoadingReview = false
        clearConfirmation()
    }

    /// A press on Approve, Request changes or Comment. A comment is sent at once. Approving and asking for changes speak
    /// for the person to their whole team, so the first press only asks "Sure?"; the second (within a few seconds) sends.
    func pressReviewButton(_ event: GitHubReviewEvent) async {
        guard canSubmit(event) else { return }
        guard event != .comment else { return await submitReview(event) }
        if confirming == event { return await submitReview(event) }
        confirming = event
        confirmingMerge = false
        confirmationGeneration += 1
        let generation = confirmationGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(confirmationSeconds * 1_000_000_000))
            if generation == confirmationGeneration { confirming = nil }
        }
    }

    // MARK: Merging

    /// The way the next merge will be done: the person's pick, or the first the repository allows if it does not allow that one.
    var effectiveMergeMethod: GitHubMergeMethod {
        let allowed = reviewDetails?.mergeMethods ?? GitHubMergeMethod.allCases
        return allowed.contains(mergeMethod) ? mergeMethod : (allowed.first ?? .merge)
    }

    /// Why Merge is not possible here, if it is not. Nil while it is (GitHub may still refuse, for rules only it knows about, and then
    /// says why). Nothing is said before the pull request has loaded: the button just waits.
    var mergeBlockReason: String? {
        guard let details = reviewDetails else { return nil }
        let pull = details.pullRequest
        switch pull.state {
        case .merged: return "This pull request is already merged."
        case .closed: return "This pull request is closed."
        case .open: break
        }
        if pull.isDraft { return "This pull request is a draft. Mark it ready for review on GitHub first." }
        if details.hasConflicts || reviewTarget?.hasConflicts == true { return "This pull request has conflicts with its base branch. Resolve them first." }
        return nil
    }

    /// Whether Merge can be pressed now: the pull request is loaded and open, and nothing else is being sent.
    var canMerge: Bool {
        guard connection == .connected, reviewTarget != nil, reviewDetails != nil, mergeBlockReason == nil else { return false }
        if merge == .merging { return false }
        if case .submitting = reviewSubmission { return false }
        return true
    }

    /// A press on Merge. It changes the base branch for the whole team, so the first press only asks "Sure?"; the second (within a few
    /// seconds) merges.
    func pressMergeButton() async {
        guard canMerge else { return }
        if confirmingMerge { return await mergePullRequest() }
        confirming = nil
        confirmingMerge = true
        confirmationGeneration += 1
        let generation = confirmationGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(confirmationSeconds * 1_000_000_000))
            if generation == confirmationGeneration { confirmingMerge = false }
        }
    }

    private func mergePullRequest() async {
        guard canMerge, let token, let target = reviewTarget, let details = reviewDetails else { return }
        let generation = reviewGeneration
        let method = effectiveMergeMethod
        let repo = GitHubRepoRef(fullName: target.repoFullName)
        clearConfirmation()
        merge = .merging
        message = nil
        do {
            try await api.mergePullRequest(token: token, repo, number: target.number, method: method, sha: details.headSHA)
            guard generation == reviewGeneration else { return }
            merge = .done(method)
            if var current = reviewDetails {
                current.pullRequest.state = .merged
                reviewDetails = current
            }
            reviewTarget?.state = .merged
            await refreshLists()   // it is no longer open, so it leaves the lists
        } catch is CancellationError {
            if generation == reviewGeneration { merge = .idle }
        } catch {
            guard generation == reviewGeneration else { return }
            merge = .idle
            handle(error, doing: "merge the pull request")
            // GitHub says the branch moved on, or the rules are not met: look again, so the next press names the newest commit.
            if case GitHubError.validation = error { await reloadReviewDetails(generation: generation) }
        }
    }

    /// Reads the open pull request again (quietly: what is shown stays until the new answer is there, and no message is raised).
    private func reloadReviewDetails(generation: Int) async {
        guard let token, let target = reviewTarget else { return }
        guard let fresh = try? await api.pullRequestDetails(token: token, GitHubRepoRef(fullName: target.repoFullName), number: target.number),
              generation == reviewGeneration else { return }
        reviewDetails = fresh
    }

    // MARK: Reading the discussion

    /// Everything said on the open pull request, oldest first: the reviews (from its details) and the comments.
    var reviewDiscussion: [GitHubDiscussionItem] {
        let comments: [GitHubDiscussionItem]
        if case .loaded(let items) = reviewComments { comments = items } else { comments = [] }
        return GitHubDiscussionItem.timeline(reviews: reviewDetails?.reviews ?? [], comments: comments)
    }

    /// Loads the comments of the open pull request, once. The review panel asks when it is big enough to show them (Max and focus
    /// mode), like the changed files.
    func loadReviewComments() async {
        guard connection == .connected, let token, let target = reviewTarget else { return }
        switch reviewComments {
        case .loading, .loaded: return
        case .idle, .failed: break
        }
        let generation = reviewGeneration
        reviewComments = .loading
        do {
            let items = try await api.pullRequestComments(token: token, GitHubRepoRef(fullName: target.repoFullName), number: target.number)
            guard generation == reviewGeneration else { return }
            reviewComments = .loaded(items)
        } catch is CancellationError {
            if generation == reviewGeneration { reviewComments = .idle }
        } catch {
            guard generation == reviewGeneration else { return }
            reviewComments = .failed   // the reviews still show; the panel says the comments could not be loaded
        }
    }

    private func clearConfirmation() {
        confirming = nil
        confirmingMerge = false
        confirmationGeneration += 1
    }

    private func submitReview(_ event: GitHubReviewEvent) async {
        guard canSubmit(event), let token, let target = reviewTarget else { return }
        let generation = reviewGeneration
        clearConfirmation()
        reviewSubmission = .submitting(event)
        message = nil
        do {
            let sent = try await api.submitReview(
                token: token, GitHubRepoRef(fullName: target.repoFullName), number: target.number, event: event, body: reviewComment)
            guard generation == reviewGeneration else { return }
            reviewSubmission = .done(event)
            reviewComment = ""
            // Show where the person stands now, without waiting for another round trip.
            if var details = reviewDetails {
                details.reviews.append(sent)
                reviewDetails = details
            }
            await refreshLists()   // a pull request that was waiting on this review no longer is
        } catch is CancellationError {
            if generation == reviewGeneration { reviewSubmission = .idle }
        } catch {
            guard generation == reviewGeneration else { return }
            reviewSubmission = .idle   // the comment stays, so nothing the person wrote is lost
            handle(error, doing: "send the review")
        }
    }

    // MARK: Copying

    func copyLink(of pullRequest: GitHubPullRequest) {
        copy(pullRequest.url.absoluteString, id: pullRequest.id)
    }

    func copyMarkdown(of pullRequest: GitHubPullRequest) {
        copy(pullRequest.markdownLink, id: pullRequest.id + "#markdown")
    }

    func copyTitleAndLink(of pullRequest: GitHubPullRequest) {
        copy(pullRequest.titleAndLink, id: pullRequest.id + "#title")
    }

    private func copy(_ text: String, id: String) {
        writeToClipboard(text)
        copiedID = id
        copiedGeneration += 1
        let generation = copiedGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(copiedSeconds * 1_000_000_000))
            if generation == copiedGeneration { copiedID = nil }
        }
    }

    // MARK: The person's pull requests

    func refreshLists() async {
        guard connection == .connected, let token, !listsLoading, now() >= pausedUntil else { return }
        listsLoading = true
        defer { listsLoading = false }
        do {
            let lists = try await api.pullRequestLists(token: token)
            myPullRequests = lists.mine
            reviewRequests = lists.review
            listsLoaded = true
            if message?.isError == true { message = nil }
        } catch is CancellationError {
        } catch {
            handle(error, doing: nil)
        }
    }

    /// Loads the lists only if they have not been loaded yet (the New PR view wants them just to know which branches
    /// already have a pull request).
    private func loadListsIfNeeded() async {
        if !listsLoaded { await refreshLists() }
    }

    // MARK: Searching a repository's pull requests

    /// Every repository the account can reach that can hold pull requests to look at (a read-only one can be searched
    /// too, unlike one a new pull request can start from), matching what was typed.
    func searchableRepos(matching query: String) -> [GitHubRepo] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return repos.filter { !$0.isDisabled && (needle.isEmpty || $0.fullName.lowercased().contains(needle)) }
    }

    func selectSearchRepo(_ chosen: GitHubRepo) {
        searchGeneration += 1
        searchRepo = chosen
        searchResults = []
        searchLoaded = false
        isSearching = false
    }

    /// A repository typed or pasted in for searching. A link to a pull request goes one step further: it opens that pull
    /// request for review (see `openPullRequest(link:)`).
    func selectSearchRepo(typed text: String) async {
        if GitHubPullRequestReference.parse(text) != nil {
            _ = await openPullRequest(link: text)
            return
        }
        guard connection == .connected, let token, let reference = GitHubRepoRef.parse(text) else {
            message = Message(text: "Type a repository as owner/name, or paste its link.", isError: true)
            return
        }
        isLookingUp = true
        defer { isLookingUp = false }
        do {
            let found = try await api.repo(token: token, reference)
            guard !found.isDisabled else {
                message = Message(text: "\(found.fullName) is disabled.", isError: true)
                return
            }
            if !repos.contains(where: { $0.id == found.id }) { repos.insert(found, at: 0) }
            selectSearchRepo(found)
        } catch {
            handle(error, doing: "look up \(reference.fullName)", notFound: "GitHub can't find \(reference.fullName), or your token can't see it.")
        }
    }

    /// A pull request link (or `owner/repo#123`) was pasted: its repository becomes the one being searched, and the pull
    /// request opens for review, so the person can act on it straight away. Returns whether it opened.
    func openPullRequest(link text: String) async -> Bool {
        guard connection == .connected, let token, let reference = GitHubPullRequestReference.parse(text) else { return false }
        isLookingUp = true
        defer { isLookingUp = false }
        do {
            // The repository: any the account can see (it need not be one a new pull request could start from).
            if searchRepo?.fullName.lowercased() != reference.repo.fullName.lowercased() {
                let found = try await api.repo(token: token, reference.repo)
                guard !found.isDisabled else {
                    message = Message(text: "\(found.fullName) is disabled.", isError: true)
                    return false
                }
                if !repos.contains(where: { $0.id == found.id }) { repos.insert(found, at: 0) }
                selectSearchRepo(found)
            }
            guard let pull = try await api.pullRequest(token: token, reference.repo, number: reference.number) else {
                message = Message(text: "There's no pull request #\(reference.number) in \(reference.repo.fullName).", isError: true)
                return false
            }
            await openReview(pull)
            return true
        } catch {
            handle(error, doing: "open that pull request", notFound: "GitHub can't find \(reference.repo.fullName), or your token can't see it.")
            return false
        }
    }

    func clearSearchRepo() {
        searchGeneration += 1
        searchRepo = nil
        searchResults = []
        searchLoaded = false
        isSearching = false
    }

    /// Looks for pull requests in the search repository. A number or a link names one pull request; `@name` means the ones
    /// that person opened; nothing at all lists the latest. See `GitHubSearch`.
    func search(_ text: String) async {
        guard connection == .connected, let token, let repo = searchRepo, now() >= pausedUntil else { return }
        searchGeneration += 1
        let generation = searchGeneration
        isSearching = true
        do {
            let found: [GitHubPullRequest]
            switch GitHubSearch.plan(for: text, in: repo.reference, openOnly: searchOpenOnly) {
            case .number(let number):
                found = try await api.pullRequest(token: token, repo.reference, number: number).map { [$0] } ?? []
            case .search(let query):
                found = try await api.searchPullRequests(token: token, query: query)
            }
            guard generation == searchGeneration else { return }   // the person has typed something newer since
            searchResults = found
            searchLoaded = true
            isSearching = false
        } catch is CancellationError {
            if generation == searchGeneration { isSearching = false }
        } catch {
            guard generation == searchGeneration else { return }
            isSearching = false
            handle(error, doing: "search", notFound: "GitHub can't find that repository, or your token can't see it.")
        }
    }

    // MARK: Internals

    private func loadTokenIfNeeded() {
        guard !tokenLoaded else { return }
        tokenLoaded = true
        isReady = true
        if let saved = tokens.load(), !saved.isEmpty {
            token = saved
            connection = .connected
        }
    }

    private func refreshAccount() async {
        guard let token else { return }
        do {
            account = try await api.account(token: token)
        } catch is CancellationError {
        } catch {
            handle(error, doing: nil)
        }
    }

    private func scheduleTimer() {
        guard timer == nil, refreshInterval > 0 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.section != .newPullRequest else { return }
                await self.refreshLists()
            }
        }
    }

    private func reset() {
        account = nil
        message = nil
        repos = []
        reposLoaded = false
        reposLoading = false
        repo = nil
        branches = []
        branchesLoading = false
        branchesFailed = false
        endBranchSearch()
        base = nil
        head = nil
        title = ""
        body = ""
        titleEdited = false
        bodyEdited = false
        isDraft = false
        comparison = .none
        existingPullRequest = nil
        creation = .idle
        isLookingUp = false
        myPullRequests = []
        reviewRequests = []
        listsLoaded = false
        listsLoading = false
        searchRepo = nil
        searchResults = []
        searchLoaded = false
        isSearching = false
        searchGeneration += 1
        reviewTarget = nil
        reviewDetails = nil
        reviewFiles = .idle
        reviewComments = .idle
        reviewComment = ""
        reviewSubmission = .idle
        merge = .idle
        isLoadingReview = false
        reviewGeneration += 1
        clearConfirmation()
        copiedID = nil
        pausedUntil = .distantPast
        choiceGeneration += 1
    }

    /// The repository or a branch changed: look at how the two branches compare, and fill in the title.
    private func choiceChanged() async {
        choiceGeneration += 1
        let generation = choiceGeneration
        existingPullRequest = nil
        message = nil
        creation = .idle
        guard let token, let repo, let base, let head else {
            comparison = .none
            return
        }
        guard base != head else {
            comparison = .failed("Pick two different branches.")
            return
        }
        comparison = .loading
        do {
            let result = try await api.compare(token: token, repo.reference, base: base, head: head)
            guard generation == choiceGeneration else { return }
            comparison = .ready(result)
            if result.hasChanges, !titleEdited {
                // One commit: its first line says it best. Several: the branch name, made readable.
                let fromCommit = result.totalCommits == 1 ? result.firstCommitMessage.map(GitHubText.firstLine(of:)) : nil
                title = (fromCommit?.isEmpty == false ? fromCommit : nil) ?? GitHubText.title(fromBranch: head)
            }
        } catch is CancellationError {
        } catch {
            guard generation == choiceGeneration else { return }
            if case GitHubError.notFound = error {
                comparison = .failed("GitHub couldn't compare these branches.")
            } else if case GitHubError.unauthorized = error {
                comparison = .none
                handle(error, doing: nil)
            } else {
                comparison = .none
                handle(error, doing: "compare the branches")
            }
        }
    }

    private func handle(_ error: Error, doing action: String?, notFound: String? = nil) {
        switch error as? GitHubError {
        case .unauthorized:
            stop()
            tokens.delete()
            token = nil
            reset()
            connection = .disconnected
            message = Message(
                text: "GitHub no longer accepts this token (it may have expired or been revoked). Paste a new one to reconnect.",
                isError: true)
        case .sso(let url):
            message = Message(
                text: "Your organisation requires this token to be authorised for single sign-on before it can use its repositories.",
                isError: true,
                action: Message.Action(title: "Authorise in GitHub", url: url ?? URL(string: "https://github.com/settings/tokens")!))
        case .rateLimited(let until):
            pausedUntil = until ?? now().addingTimeInterval(60)
            let when = until.map { " It resets at \($0.formatted(date: .omitted, time: .shortened))." } ?? ""
            message = Message(text: "GitHub's request limit was reached.\(when)", isError: true)
        case .forbidden(let detail):
            let hint = (detail?.contains("not accessible") == true) ? " Give the token the “repo” permission, or access to this repository." : ""
            message = Message(text: "GitHub says this token isn't allowed to do that.\(hint)", isError: true)
        case .notFound:
            message = Message(text: notFound ?? "GitHub can't find that, or your token can't see it.", isError: true)
        case .validation(let reason):
            message = Message(text: reason, isError: true)
        case .network:
            message = Message(
                text: action.map { "Couldn't reach GitHub, so Island couldn't \($0)." } ?? "Couldn't reach GitHub.", isError: true)
        default:
            message = Message(text: action.map { "GitHub wouldn't let Island \($0). Try again." } ?? "GitHub had a problem. Try again in a moment.", isError: true)
        }
    }

    private func connectMessage(for error: Error) -> Message {
        switch error as? GitHubError {
        case .unauthorized:
            return Message(text: "GitHub didn't accept that token. Make a new one (the button above fills in what's needed) and paste it here.", isError: true)
        case .network:
            return Message(text: "Couldn't reach GitHub. Check your internet connection and try again.", isError: true)
        case .rateLimited:
            return Message(text: "GitHub is asking for a short break. Try again in a minute.", isError: true)
        case .sso(let url):
            return Message(
                text: "Your organisation requires this token to be authorised for single sign-on.", isError: true,
                action: Message.Action(title: "Authorise in GitHub", url: url ?? URL(string: "https://github.com/settings/tokens")!))
        default:
            return Message(text: "GitHub had a problem. Try again in a moment.", isError: true)
        }
    }
}
