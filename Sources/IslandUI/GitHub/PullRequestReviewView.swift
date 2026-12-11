import AppKit
import SwiftUI
import IslandCore

/// The review panel for one pull request (usually a colleague's): what it is, where you and the others stand on it, a box
/// for a comment, and Approve, Request changes, Comment and Merge. Approving, asking for changes and merging speak for you to
/// the whole team, so they take two presses: the first turns the button into "Sure?" and the second (within a few seconds) sends.
///
/// When the island is big (Max or focus mode) the changed files are shown too, beside the review, as on GitHub's "Files changed",
/// and the discussion (reviews and comments) is listed under the description.
struct PullRequestReviewView: View {
    @Bindable var controller: GitHubController

    /// From this width the changed files are shown beside the review. The usual island's panel is about 556 wide, Max and focus
    /// mode are well over a thousand on most screens.
    static let sideBySideWidth: CGFloat = 780

    var body: some View {
        if let target = controller.reviewTarget {
            GeometryReader { proxy in
                Group {
                    if proxy.size.width >= Self.sideBySideWidth { wide(target) } else { narrow(target) }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
        }
    }

    /// The usual island: everything in one column, as it always was.
    private func narrow(_ target: GitHubPullRequest) -> some View {
        VStack(spacing: 8) {
            header(target)
            // What there is to read scrolls; the actions below it never do.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    chips(target)
                    filesHint
                    reviewColumn(showsDiscussion: false)
                }
            }
            .scrollIndicators(.hidden)
            actions(target)
        }
    }

    /// Max and focus mode: the review in a narrow column on the left, the changed files taking the rest.
    private func wide(_ target: GitHubPullRequest) -> some View {
        VStack(spacing: 8) {
            header(target)
            chips(target)
            HStack(alignment: .top, spacing: 14) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) { reviewColumn(showsDiscussion: true) }
                }
                .scrollIndicators(.hidden)
                .frame(width: 300)
                PullRequestFilesView(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            actions(target)
        }
    }

    /// Where everyone stands, the box for a comment and the description; and, when there is room, what has been said about it.
    @ViewBuilder
    private func reviewColumn(showsDiscussion: Bool) -> some View {
        standing
        outcome
        if let reason = controller.reviewBlockReason { note(reason, color: IslandTheme.keepAwake) }
        commentBox
        description
        if showsDiscussion { discussion }
    }

    /// The changed files do not fit the usual island: say where to see them.
    private var filesHint: some View {
        HStack(spacing: 5) {
            Image(systemName: "rectangle.split.2x1")
            Text("Open Max or focus mode to read the changed files here.")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.white.opacity(0.4))
        .padding(.horizontal, 4)
    }

    // MARK: The top

    private func header(_ target: GitHubPullRequest) -> some View {
        let pull = controller.reviewedPullRequest ?? target
        return HStack(alignment: .top, spacing: 10) {
            Button { controller.closeReview() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.1), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Back to the list")

            VStack(alignment: .leading, spacing: 2) {
                Text(pull.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: meta(pull)).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.middle)
                if let head = pull.headBranch, let base = pull.baseBranch { branches(head: head, base: base) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func meta(_ pull: GitHubPullRequest) -> String {
        var parts = ["\(pull.repoFullName) #\(pull.number)"]
        if let author = pull.authorLogin { parts.append("by \(author)") }
        return parts.joined(separator: " · ")
    }

    /// Where the change is going and where it comes from, on a line of its own: `staging ← feature/login`. The base
    /// stays whole; a very long branch name gives way in its middle.
    private func branches(head: String, base: String) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: base).layoutPriority(1)
            Image(systemName: "arrow.left").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.4))
            Text(verbatim: head).truncationMode(.middle)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.7))
        .lineLimit(1)
    }

    // MARK: What it is

    /// The state of the checks and of the reviews, the size of the change, and a conflict warning, as small chips. The
    /// checks and the review decision come from the list the pull request was opened from; the size loads on opening.
    private func chips(_ target: GitHubPullRequest) -> some View {
        let pull = controller.reviewedPullRequest ?? target
        return HStack(spacing: 6) {
            switch target.checks {
            case .passing: chip("Checks passing", symbol: "checkmark.circle.fill", color: IslandTheme.tasks)
            case .failing: chip("Checks failing", symbol: "xmark.circle.fill", color: IslandTheme.danger)
            case .pending: chip("Checks running", symbol: "clock.fill", color: IslandTheme.keepAwake)
            case nil: EmptyView()
            }
            if pull.state == .merged { chip("Merged", symbol: "arrow.triangle.merge", color: IslandTheme.github) }
            if pull.state == .closed { chip("Closed", symbol: "xmark.circle", color: IslandTheme.danger) }
            if pull.isDraft { chip("Draft", symbol: "pencil", color: .white.opacity(0.7)) }
            if target.hasConflicts || controller.reviewDetails?.hasConflicts == true {
                chip("Conflicts", symbol: "exclamationmark.triangle.fill", color: IslandTheme.danger)
            }
            if let details = controller.reviewDetails {
                Text(verbatim: "\(details.commits) commit\(details.commits == 1 ? "" : "s") · \(details.changedFiles) file\(details.changedFiles == 1 ? "" : "s")")
                    .foregroundStyle(.white.opacity(0.6))
                Text(verbatim: "+\(details.additions)").foregroundStyle(IslandTheme.tasks)
                Text(verbatim: "−\(details.deletions)").foregroundStyle(IslandTheme.danger)
            } else if controller.isLoadingReview {
                ProgressView().controlSize(.mini)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .lineLimit(1)
    }

    private func chip(_ text: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            Text(text)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: Capsule())
        .fixedSize()
    }

    // MARK: Where everyone stands

    @ViewBuilder
    private var standing: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let mine = controller.myStanding {
                switch mine.verdict {
                case .approved: line("You approved this pull request.", color: IslandTheme.tasks, bold: true)
                case .changesRequested: line("You asked for changes on this pull request.", color: IslandTheme.focus, bold: true)
                case .dismissed: line("Your earlier review was dismissed.", color: .white.opacity(0.6), bold: false)
                default: EmptyView()
                }
            }
            if let details = controller.reviewDetails {
                if !details.approvers.isEmpty { line("Approved by \(names(details.approvers)).", color: IslandTheme.tasks.opacity(0.9), bold: false) }
                if !details.changeRequesters.isEmpty { line("Changes requested by \(names(details.changeRequesters)).", color: IslandTheme.focus, bold: false) }
            }
        }
        .padding(.horizontal, 4)
    }

    private func line(_ text: String, color: Color, bold: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: bold ? .bold : .medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "ravi, priya and sam".
    private func names(_ list: [String]) -> String {
        list.count <= 1 ? (list.first ?? "") : list.dropLast().joined(separator: ", ") + " and " + (list.last ?? "")
    }

    /// What was just sent.
    @ViewBuilder
    private var outcome: some View {
        if case .done(let method) = controller.merge {
            let base = controller.reviewedPullRequest?.baseBranch.map { " into \($0)" } ?? ""
            note("✓ Merged\(base) (\(method.done)).", color: IslandTheme.github, bold: true)
        }
        if case .done(let event) = controller.reviewSubmission {
            switch event {
            case .approve: note("✓ Approved. Your approval is on the pull request.", color: IslandTheme.tasks, bold: true)
            case .requestChanges: note("✓ Changes requested. The author has been asked to change it.", color: IslandTheme.focus, bold: true)
            case .comment: note("✓ Comment sent.", color: IslandTheme.accent, bold: true)
            }
        }
    }

    private func note(_ text: String, color: Color, bold: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11, weight: bold ? .bold : .medium))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: What to read and write

    @ViewBuilder
    private var description: some View {
        if let details = controller.reviewDetails {
            let text = details.body.trimmingCharacters(in: .whitespacesAndNewlines)
            Text(text.isEmpty ? "No description." : text)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(text.isEmpty ? 0.35 : 0.7))
                .lineLimit(6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: What has been said

    /// The reviews and comments, oldest first, as on GitHub's conversation. Only Max and focus mode show it.
    private var discussion: some View {
        let items = controller.reviewDiscussion
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Discussion").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.55))
                if !items.isEmpty { Text(verbatim: "\(items.count)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.35)) }
                if controller.reviewComments == .loading { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            ForEach(items) { discussionRow($0) }
            if controller.reviewComments == .failed {
                HStack(spacing: 8) {
                    Text("Couldn't load the comments.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    Button("Try again") { Task { await controller.loadReviewComments() } }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(IslandTheme.accent)
                }
                .padding(.horizontal, 4)
            } else if items.isEmpty, controller.reviewComments != .loading, controller.reviewDetails != nil {
                Text("No reviews or comments yet.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.35)).padding(.horizontal, 4)
            }
        }
        .task(id: controller.reviewTarget?.id) { await controller.loadReviewComments() }
    }

    private func discussionRow(_ item: GitHubDiscussionItem) -> some View {
        let accent = Self.accent(for: item.kind)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: item.authorLogin).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                if let label = Self.label(for: item.kind) {
                    Text(label.text)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(label.help)
                }
                Spacer(minLength: 0)
                if let date = item.date {
                    Text(verbatim: Self.relative.localizedString(for: date, relativeTo: Date()))
                        .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35)).lineLimit(1).fixedSize()
                }
            }
            if !item.body.isEmpty {
                Text(item.body)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(8)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static func accent(for kind: GitHubDiscussionItem.Kind) -> Color {
        switch kind {
        case .approved: IslandTheme.tasks
        case .changesRequested: IslandTheme.focus
        case .reviewed, .comment, .inline: .white
        }
    }

    /// What to say next to the author, and the full text for its tooltip.
    private static func label(for kind: GitHubDiscussionItem.Kind) -> (text: String, help: String)? {
        switch kind {
        case .approved: ("approved", "Approved")
        case .changesRequested: ("requested changes", "Requested changes")
        case .reviewed: ("reviewed", "Left a review")
        case .comment: nil
        case .inline(let path, let line):
            ("on \((path as NSString).lastPathComponent)\(line.map { ":\($0)" } ?? "")", "Comment on \(path)\(line.map { ", line \($0)" } ?? "")")
        }
    }

    private var commentBox: some View {
        ZStack(alignment: .topLeading) {
            ToolTextView(text: $controller.reviewComment, isEditable: true)
            if controller.reviewComment.isEmpty {
                Text("Leave a comment (needed to request changes)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.leading, ToolTextView.inset.width)
                    .padding(.top, ToolTextView.inset.height)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 54)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: The actions

    private func actions(_ target: GitHubPullRequest) -> some View {
        let sending: GitHubReviewEvent? = { if case .submitting(let event) = controller.reviewSubmission { event } else { nil } }()
        return HStack(spacing: 8) {
            iconButton("doc.on.doc", help: "Copy the link") { controller.copyLink(of: target) }
            iconButton("arrow.up.right", help: "Open on GitHub") { NSWorkspace.shared.open(target.url) }
            Spacer(minLength: 0)
            actionButton(.comment, title: "Comment", sendingTitle: "Sending…", color: nil, sending: sending)
            actionButton(.requestChanges, title: "Request changes", sendingTitle: "Sending…", color: IslandTheme.focus, sending: sending)
            actionButton(.approve, title: "Approve", sendingTitle: "Approving…", color: IslandTheme.tasks, sending: sending)
            if controller.reviewedPullRequest?.state == .open { mergeControl(target) }
        }
    }

    /// Merge, with a small menu next to it for the other ways to merge when the repository allows more than one. Like Approve it takes
    /// two presses; and when the checks are not passing the second press says so ("Merge anyway?").
    private func mergeControl(_ target: GitHubPullRequest) -> some View {
        let color = IslandTheme.github
        let method = controller.effectiveMergeMethod
        let methods = controller.reviewDetails?.mergeMethods ?? [.merge]
        let asking = controller.confirmingMerge
        let busy = controller.merge == .merging
        let enabled = controller.canMerge
        let checksOK = target.checks == nil || target.checks == .passing
        let label = busy ? "Merging…" : (asking ? (checksOK ? "Sure? \(Self.buttonTitle(method))" : "Merge anyway?") : Self.buttonTitle(method))
        let picks = methods.count > 1
        return HStack(spacing: 0) {
            Button { Task { await controller.pressMergeButton() } } label: {
                HStack(spacing: 5) {
                    if busy { ProgressView().controlSize(.mini) }
                    Text(label)
                }
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, 14)
                .padding(.trailing, picks ? 8 : 14)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .help(controller.mergeBlockReason ?? "\(method.title): \(method.summary) (press twice)")

            if picks {
                Menu {
                    Picker("Merge method", selection: Binding(get: { controller.effectiveMergeMethod }, set: { controller.mergeMethod = $0 })) {
                        ForEach(methods, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 24, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(busy)
                .help("Choose how to merge")
            }
        }
        .foregroundStyle(asking ? Color.black : color)
        .background(asking ? color : color.opacity(0.18), in: Capsule())
        .clipShape(Capsule())
        .opacity(enabled || busy ? 1 : 0.35)
    }

    private static func buttonTitle(_ method: GitHubMergeMethod) -> String {
        switch method {
        case .merge: "Merge"
        case .squash: "Squash & merge"
        case .rebase: "Rebase & merge"
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// One of the three actions. A coloured one is solid once pressed ("Sure?"), so it is clear which is about to be sent.
    private func actionButton(_ event: GitHubReviewEvent, title: String, sendingTitle: String, color: Color?, sending: GitHubReviewEvent?) -> some View {
        let enabled = controller.canSubmit(event)
        let asking = controller.confirming == event
        let busy = sending == event
        let label = busy ? sendingTitle : (asking ? "Sure? \(title)" : title)
        return Button { Task { await controller.pressReviewButton(event) } } label: {
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini) }
                Text(label)
            }
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 30)
            .foregroundStyle(asking ? Color.black : (color == nil ? Color.white : color!))
            .background(asking ? (color ?? Color.white) : (color?.opacity(0.18) ?? Color.white.opacity(0.14)), in: Capsule())
            .opacity(enabled || busy ? 1 : 0.35)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(helpText(for: event, enabled: enabled))
    }

    private func helpText(for event: GitHubReviewEvent, enabled: Bool) -> String {
        switch event {
        case .approve: return "Approve this pull request (press twice)"
        case .requestChanges: return enabled ? "Ask the author to change something (press twice)" : "Write a comment first: say what needs changing"
        case .comment: return enabled ? "Leave a comment without approving or rejecting" : "Write a comment first"
        }
    }
}
