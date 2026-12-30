import Foundation
import Observation

/// One optional source shared by native Home and the Shorts pager. Signing
/// in to a different service never silently opts the user into this one.
@MainActor @Observable
final class YouTubeHome {
    enum Failure: LocalizedError, Equatable {
        case signedOut, empty, unavailable, storage

        var errorDescription: String? {
            switch self {
            case .signedOut: "Sign in to YouTube again to get recommendations."
            case .empty: "YouTube didn’t return any Home videos. Check your YouTube history settings."
            case .unavailable: "Can’t reach YouTube Home. Pull down on Home to retry."
            case .storage: "Can’t access this connection in Keychain. Unlock the device and try again."
            }
        }
    }

    private(set) var connection: UUID?
    private(set) var searchConnection: UUID?
    private(set) var historyConnection: UUID?
    let history = YouTubeHistorySync()
    private(set) var identity: HomeIdentity?
    private(set) var directory: YouTubeDirectory?
    @ObservationIgnored private var directoryRequest: UUID?
    @ObservationIgnored private var lastDirectoryCheck: ContinuousClock.Instant?
    let portrait: WatchAccountPortrait
    @ObservationIgnored var onChannelChanged: (() -> Void)?
    private(set) var problem: Failure?
    private(set) var stored = false

    @ObservationIgnored private let storage: any AccountSecureStorage
    @ObservationIgnored private let client: YouTubeHomeClient
    @ObservationIgnored private var session: HomeSession?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var pages = [YouTubeHomePage]()
    @ObservationIgnored private var inFlight: Task<YouTubeHomePage, Error>?
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?

    init(storage: any AccountSecureStorage, client: YouTubeHomeClient = .live, portraitDirectory: URL? = nil) {
        self.storage = storage
        self.client = client
        portrait = WatchAccountPortrait(directory: portraitDirectory)
        do {
            guard let data = try storage.read() else { return }
            stored = true
            activate(try JSONDecoder().decode(HomeSession.self, from: data))
        } catch { problem = .storage }
    }

    private func activate(_ saved: HomeSession) {
        session = saved
        identity = saved.identity
        portrait.restore(for: saved.identity?.channel.id)
        connection = saved.id
        searchConnection = saved.personalSearch == true ? saved.id : nil
        historyConnection = saved.savePlays == true ? saved.id : nil
    }

    func connect(_ cookies: [YouTubeAccountCookie]) async throws {
        let attempt = revision
        var candidate: HomeSession
        do { candidate = try HomeSession(cookies: cookies) }
        catch { throw Failure.signedOut }
        let page: YouTubeHomePage
        do { page = try await client.page(session: candidate, cursor: nil) }
        catch YouTubeError.signIn { throw Failure.signedOut }
        catch { try Task.checkCancellation(); throw Failure.unavailable }
        try Task.checkCancellation()
        guard revision == attempt else { throw CancellationError() }
        guard !page.videos.isEmpty else { throw Failure.empty }
        do { candidate.identity = try await client.identity(session: candidate) }
        catch YouTubeError.signIn { throw Failure.signedOut }
        catch AccountError.invalidSession { throw Failure.signedOut }
        catch { candidate.identity = nil } // Use a private session profile until we can verify a channel.
        try Task.checkCancellation()
        guard revision == attempt else { throw CancellationError() }
        // Apply defaults only at a successful new sign-in. Restoring an
        // existing connection must respect its saved settings.
        candidate.personalSearch = true
        candidate.savePlays = true
        do { try storage.write(JSONEncoder().encode(candidate)) }
        catch { throw Failure.storage }
        discardPages()
        history.cancel()
        portrait.disconnect()
        directory = nil
        directoryRequest = nil
        lastDirectoryCheck = nil
        pages = [page]
        lastRefresh = .now
        problem = nil
        stored = true
        activate(candidate)
        onChannelChanged?()
    }

    func refreshIdentity() async {
        guard let snapshot = session, snapshot.id == connection else { return }
        do {
            guard let next = try await client.identity(session: snapshot),
                  !Task.isCancelled, var current = session, current.id == snapshot.id else { return }
            if let prior = identity, prior.channel.id != next.channel.id {
                // A different channel must expressly opt in again.
                expire()
                return
            }
            if next != identity {
                current.identity = next
                try storage.write(JSONEncoder().encode(current))
                session = current
                let changed = identity?.channel.id != next.channel.id
                identity = next
                portrait.restore(for: next.channel.id)
                if changed { onChannelChanged?() }
            }
        } catch {
            guard connection == snapshot.id, !Task.isCancelled else { return }
            if error as? YouTubeError == .signIn || error as? AccountError == .invalidSession { expire() }
        }
    }

    func refreshProgress(force: Bool = false) async {
        guard let session, session.savePlays == true, session.id == historyConnection else { return }
        await history.refresh(client: client, session: session, force: force)
    }

    /// Prefer the single YouTube subscriptions timeline over looking up each
    /// channel's uploads. With two sessions, require a verified channel match.
    func subscriptionsSource(google: String?) -> UUID? {
        guard google == nil || google == identity?.channel.id else { return nil }
        return connection
    }

    func subscriptionFeed(source: UUID, cursor: YouTubeHomePage.Cursor?) async throws -> YouTubeHomePage {
        try await read(source) { client, session in
            try await client.page(session: session, cursor: cursor, collection: .subscriptions)
        }
    }

    /// One read for visible subscribe buttons, shared by search, the player
    /// and channels. Never page through the account to look up a single row.
    func prepareSubscriptionLabels() async {
        guard let connection, !Task.isCancelled, directoryRequest == nil,
              directory?.hasAppendedPages != true,
              lastDirectoryCheck.map({ $0.duration(to: .now) >= .seconds(300) }) ?? true else { return }
        try? await loadDirectory(source: connection, reset: true)
    }

    func loadDirectory(source: UUID, reset: Bool) async throws {
        guard source == connection, !Task.isCancelled else { throw CancellationError() }
        let cursor = reset ? nil : directory?.next
        guard reset || cursor != nil else { return }
        let request = UUID()
        directoryRequest = request
        if reset { lastDirectoryCheck = .now }
        defer {
            if directoryRequest == request {
                directoryRequest = nil
                if Task.isCancelled && reset { lastDirectoryCheck = nil }
            }
        }
        let page = try await read(source) { client, session in
            try await client.subscribedChannels(session: session, cursor: cursor)
        }
        guard directoryRequest == request else { throw CancellationError() }
        if reset { directory = page }
        else if directory?.next == cursor { directory?.append(page) }
    }

    private func read<Result: Sendable>(_ source: UUID,
        request: (YouTubeHomeClient, HomeSession) async throws -> Result) async throws -> Result {
        guard let session, source == connection, session.id == source else { throw CancellationError() }
        do {
            let result = try await request(client, session)
            try Task.checkCancellation()
            guard connection == source else { throw CancellationError() }
            return result
        } catch {
            guard !Task.isCancelled, connection == source else { throw CancellationError() }
            if error as? YouTubeError == .signIn || error as? AccountError == .invalidSession { expire() }
            throw error
        }
    }

    func usePersonalSearch(_ enabled: Bool) throws {
        guard var current = session else { throw Failure.signedOut }
        current.personalSearch = enabled
        do { try storage.write(JSONEncoder().encode(current)) }
        catch { throw Failure.storage }
        session = current
        searchConnection = enabled ? current.id : nil
    }

    func savePlays(_ enabled: Bool) throws {
        guard var current = session else { throw Failure.signedOut }
        current.savePlays = enabled
        do { try storage.write(JSONEncoder().encode(current)) }
        catch { throw Failure.storage }
        history.cancel()
        session = current
        historyConnection = enabled ? current.id : nil
    }

    func record(_ portion: YouTubeWatchedPortion, for viewing: YouTubeViewing) {
        guard let session, session.savePlays == true, viewing.source == historyConnection,
              viewing.source == session.id else { return }
        history.enqueue(portion, viewing: viewing, client: client, session: session)
    }

    func search(_ query: String, cursor: YouTubeHomePage.Cursor?, source: UUID) async throws -> YouTubeSearch {
        guard let session, source == searchConnection, source == session.id, !Task.isCancelled else { throw CancellationError() }
        do {
            let result = try await client.search(query, cursor: cursor, session: session)
            guard !Task.isCancelled, source == searchConnection else { throw CancellationError() }
            return result
        } catch {
            guard !Task.isCancelled, source == searchConnection else { throw CancellationError() }
            if error as? YouTubeError == .signIn || error is AccountError { expire() }
            throw error
        }
    }

    func disconnect() throws {
        // Stop using the old session even if Keychain is temporarily locked.
        discardPages()
        history.cancel()
        portrait.disconnect()
        directory = nil
        directoryRequest = nil
        lastDirectoryCheck = nil
        identity = nil
        session = nil
        connection = nil
        searchConnection = nil
        historyConnection = nil
        onChannelChanged?()
        do {
            try storage.write(Data())
            stored = false
            problem = nil
        } catch {
            problem = .storage
            throw Failure.storage
        }
    }

    private func expire() {
        do {
            try disconnect()
            problem = .signedOut
        } catch { problem = .storage }
    }

    func discardPages() {
        revision = UUID()
        inFlight?.cancel()
        inFlight = nil
        pages.removeAll()
        lastRefresh = nil
    }

    private func page(_ index: Int, source: UUID) async throws -> YouTubeHomePage? {
        guard let session, session.id == source, source == connection else { throw CancellationError() }
        let current = revision
        // A refresh or memory warning can retire an old page chain.
        guard index >= 0, index < 20 else { return nil }
        while pages.count <= index {
            try Task.checkCancellation()
            let offset = pages.count
            let cursor = pages.last?.next
            guard offset == 0 || cursor != nil else { return nil }
            let running = inFlight ?? Task { [client] in try await client.page(session: session, cursor: cursor) }
            inFlight = running
            do {
                let page = try await running.value
                guard current == revision, connection == source else { throw CancellationError() }
                // Both consumers can await the same request.
                if pages.count == offset {
                    inFlight = nil
                    if offset == 0 {
                        guard !page.videos.isEmpty else { throw Failure.empty }
                        lastRefresh = .now
                    }
                    pages.append(page)
                    problem = nil
                }
            } catch {
                guard current == revision, connection == source else { throw CancellationError() }
                if inFlight == running { inFlight = nil }
                if error is CancellationError { throw error }
                if error as? YouTubeError == .signIn || error is AccountError {
                    expire()
                } else {
                    problem = error as? Failure ?? .unavailable
                }
                throw problem ?? .unavailable
            }
        }
        try Task.checkCancellation()
        return pages[index]
    }

    // Pulling to refresh is a read. Compare against the old screen locally,
    // without sending impressions, skips or feedback to change the ranking.
    static func refreshed(_ rows: [WatchVideo], previous: [WatchVideo], shelf: Int) -> [WatchVideo] {
        guard !previous.isEmpty, rows.count > 1 else { return rows }
        let seen = Set(previous.map(\.id))
        let new = rows.filter { !seen.contains($0.id) }
        if !new.isEmpty { return new + rows.filter { seen.contains($0.id) } }
        // If every result repeats, move through YouTube's actual list one
        // screen at a time, keeping the rest available further down.
        guard let lead = previous.first, let index = rows.firstIndex(where: { $0.id == lead.id }) else { return rows }
        let offset = (index + (rows.count > shelf ? shelf : 1)) % rows.count
        return Array(rows[offset...] + rows[..<offset])
    }

    func recommendations(source: UUID, start: Int, after existing: [WatchVideo], feedback: WatchFeedback,
                         hidden: Set<String>, showShorts: Bool, clipsOnly: Bool = false,
                         refresh: Bool = false, replacing previous: [WatchVideo] = [],
                         neededClips: Int = 0) async throws -> (rows: [WatchVideo], next: Int?) {
        guard source == connection else { throw CancellationError() }
        guard (0..<20).contains(start) else { return ([], nil) }
        if start == 0, refresh || (problem != nil && inFlight == nil) ||
            (lastRefresh.map({ $0.duration(to: .now) > .seconds(600) }) ?? false) { discardPages() }
        // An old cursor from the UI cannot restart dozens of requests after
        // memory pressure or a refresh in the other tab.
        let cachedThrough = pages.count
        var index = start > cachedThrough ? 0 : start
        var clips = [WatchVideo]()
        var movies = [WatchVideo]()
        var more = false
        // The Shorts pager starts at zero to reuse all Home shelves. Rows
        // already in memory don't count against the per-load network budget.
        let limit = min(20, cachedThrough + 3)
        let precedingClips = existing.filter(\.identifiedShort)
        let precedingMovies = existing.filter { !$0.identifiedShort }
        let replacing = refresh && start == 0 && !clipsOnly ? previous : []
        let oldIDs = Set(replacing.map(\.id))
        var seekingFreshPage = false
        // Only a visible Home shortfall can ask for an extra continuation.
        // Count the eligible tiles the user can still see, not a finished
        // Short that remains in our deduplication list.
        let visibleClips = neededClips > 0 ? precedingClips.filter {
            feedback.includes($0) && !hidden.contains($0.id)
        }.count : 0
        let fillTo = start > 0 && showShorts && !clipsOnly ? max(0, neededClips - visibleClips) : 0
        var seekingClips = false
        let chain = revision
        repeat {
            let result: YouTubeHomePage?
            do { result = try await page(index, source: source) }
            catch {
                // Failure of the optional second read must not throw away
                // a valid first response. Pagination can retry that cursor.
                guard seekingFreshPage || seekingClips, !(error is CancellationError), !Task.isCancelled,
                      connection == source, revision == chain, problem == .unavailable else { throw error }
                problem = nil
                break
            }
            guard let input = result else {
                more = false
                break
            }
            let items = input.videos.filter {
                feedback.includes($0) && !hidden.contains($0.id) && (showShorts || !$0.identifiedShort)
            }
            let distinct = WatchFeed.distinct(items, excluding: existing + clips + movies)
            for item in distinct {
                if item.identifiedShort { clips.append(item) }
                else if !clipsOnly { movies.append(item) }
            }
            index += 1
            more = input.next != nil && index < 20
            // Spend at most one extra request on a stale opening. Always
            // continue the new browse response, never reuse an old cursor.
            let opening = movies.isEmpty ? clips.prefix(4) : movies.prefix(3)
            seekingFreshPage = index == 1 && !oldIDs.isEmpty && !opening.isEmpty
                && opening.filter { oldIDs.contains($0.id) }.count * 2 >= opening.count
            // A continuation can be all movies, even when a later one has
            // Shorts. Preserve its movies and the original network budget.
            seekingClips = fillTo > 0 && clips.count < fillTo && (!movies.isEmpty || !clips.isEmpty)
        } while more && index < limit && (seekingFreshPage || seekingClips || (movies.isEmpty && clips.isEmpty))
        if !replacing.isEmpty {
            movies = Self.refreshed(movies, previous: replacing.filter { !$0.identifiedShort }, shelf: 3)
            clips = Self.refreshed(clips, previous: replacing.filter(\.identifiedShort), shelf: 4)
        }
        let rows = WatchFeed.arranged(movies, short: false, after: precedingMovies)
            + WatchFeed.arranged(clips, short: true, after: precedingClips)
        return (rows, more ? index : nil)
    }
}
