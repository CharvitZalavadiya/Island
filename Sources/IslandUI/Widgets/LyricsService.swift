import Foundation
import Observation
import IslandCore

/// Asks a lyrics service about a song. The real one asks LRCLIB; tests use a stand-in.
protocol LyricsFetching: Sendable {
    func lookup(title: String, artist: String, album: String?, duration: TimeInterval?) async throws -> LyricsLookup
}

/// LRCLIB over the internet, in an ephemeral session (nothing is kept on disk). A song it does not know (404) is an answer, not a failure.
final class LRCLibFetcher: LyricsFetching, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }

    func lookup(title: String, artist: String, album: String?, duration: TimeInterval?) async throws -> LyricsLookup {
        let request = LyricsRequests.get(title: title, artist: artist, album: album, duration: duration)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LyricsError.unavailable
        }
        guard let http = response as? HTTPURLResponse else { throw LyricsError.unavailable }
        switch http.statusCode {
        case 200..<300: return try LyricsDecoding.lookup(from: data)
        case 404: return .notFound
        default: throw LyricsError.unavailable
        }
    }
}

/// The lyrics of the song that is playing, for the widget board. It asks only when lyrics are switched on and the board is showing,
/// remembers what it was told (so a song that comes round again is not asked about twice), and never asks about a song with no artist.
@Observable
@MainActor
final class LyricsService {
    enum State: Equatable {
        /// Not asked: lyrics are off, or nothing is playing.
        case idle
        case loading
        case found(Lyrics)
        case instrumental
        case notFound
        /// The service could not be reached; the next look at the same song asks again.
        case failed
    }

    private(set) var state: State = .idle

    @ObservationIgnored private let fetcher: LyricsFetching
    @ObservationIgnored private var remembered: [String: LyricsLookup] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var currentKey: String?
    private static let rememberedLimit = 30

    init(fetcher: LyricsFetching = LRCLibFetcher()) { self.fetcher = fetcher }

    /// What is wanted now: the song playing (nil for none) and whether lyrics are switched on.
    func update(for track: NowPlayingTrack?, enabled: Bool) {
        guard enabled, let track, let artist = track.artist?.trimmingCharacters(in: .whitespaces), !artist.isEmpty,
            !track.title.trimmingCharacters(in: .whitespaces).isEmpty
        else {
            reset()
            return
        }
        let key = [track.title, artist, track.album ?? "", String(Int((track.duration ?? 0).rounded()))].joined(separator: "|").lowercased()
        if key == currentKey, state != .failed { return }
        task?.cancel()
        currentKey = key
        if let known = remembered[key] {
            state = Self.state(for: known)
            return
        }
        state = .loading
        task = Task { [weak self, fetcher] in
            let result: Result<LyricsLookup, Error>
            do {
                result = .success(try await fetcher.lookup(title: track.title, artist: artist, album: track.album, duration: track.duration))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            self?.finish(result, key: key)
        }
    }

    /// Forgets what is shown (the board went away, or lyrics were switched off). What was remembered stays.
    func reset() {
        task?.cancel()
        task = nil
        currentKey = nil
        state = .idle
    }

    private func finish(_ result: Result<LyricsLookup, Error>, key: String) {
        guard key == currentKey else { return }
        switch result {
        case .success(let lookup):
            remembered[key] = lookup
            order.append(key)
            if order.count > Self.rememberedLimit { remembered[order.removeFirst()] = nil }
            state = Self.state(for: lookup)
        case .failure:
            state = .failed
        }
    }

    private static func state(for lookup: LyricsLookup) -> State {
        switch lookup {
        case .found(let lyrics): .found(lyrics)
        case .instrumental: .instrumental
        case .notFound: .notFound
        }
    }
}
