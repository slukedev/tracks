import Foundation
import Observation

/// What the streaming catalog asks a server. ``TracksideClient`` in the app; a fake in tests.
/// Everything here runs off the main actor, the asking and the reading of the answers.
public protocol CatalogService: Sendable {
    func catalogServices() async throws -> TracksideCatalogServiceList
    func searchCatalog(_ query: String, types: [TracksideClient.CatalogType], services: [String], limit: Int) async throws -> TracksideCatalogSearch
    func catalogItem(_ ref: String, cursor: String?, limit: Int?) async throws -> TracksideCatalogItem
    func catalogLibrary(service id: String, kind: TracksideCatalogLibraryPage.Kind, cursor: String?, limit: Int) async throws -> TracksideCatalogLibraryPage
    func catalogRecommendations(services: [String], limit: Int) async throws -> TracksideCatalogRecommendations
}

extension CatalogService {
    /// A server without the services' picks has no route for them.
    public func catalogRecommendations(services: [String], limit: Int) async throws -> TracksideCatalogRecommendations {
        throw TracksideError.notFound
    }
}

extension TracksideClient: CatalogService {}

/// A music service on one of your servers. Two servers' services never mix.
public struct CatalogServiceAddress: Hashable, Sendable, Identifiable {
    public let serverID: String
    public let serviceID: String

    public var id: String { "\(serverID)/\(serviceID)" }

    public init(serverID: String, serviceID: String) {
        self.serverID = serverID
        self.serviceID = serviceID
    }
}

/// A service that can be searched now, and where it is.
public struct SearchableService: Identifiable, Sendable, Hashable {
    public let address: CatalogServiceAddress
    public let service: TracksideCatalogService

    public var id: String { address.id }

    public init(address: CatalogServiceAddress, service: TracksideCatalogService) {
        self.address = address
        self.service = service
    }
}

/// Why the services' results aren't there, in words to show calmly in their place.
public enum CatalogUnavailable: Error, Sendable, Equatable {
    /// The server can't reach its services right now.
    case unreachable
    /// Every service asked needs signing in again where the services are set up.
    case signedOut(service: String)
    /// The server didn't answer.
    case serverUnreachable
    /// Too many searches at once.
    case busy

    public var message: String {
        switch self {
        case .unreachable: String(localized: "Music services aren't available right now.")
        case .signedOut(let service): String(localized: "Sign in to \(service) again on your server.")
        case .serverUnreachable: String(localized: "Couldn't reach your server.")
        case .busy: String(localized: "Too many searches at once. Try again in a moment.")
        }
    }

    static func from(_ error: any Error, service: String?) -> CatalogUnavailable {
        switch error {
        case TracksideError.conflict(let reason) where reason == "service_signed_out":
            return .signedOut(service: service ?? String(localized: "the service"))
        case TracksideError.rateLimited: return .busy
        case TracksideError.unavailable: return .unreachable
        case is URLError: return .serverUnreachable
        default: return .unreachable
        }
    }
}

/// One search of the services on every server that has them.
public struct CatalogSearchAnswer: Sendable, Equatable {
    public var query: String
    /// What each server's services found, by server id.
    public var found: [String: TracksideCatalogSearch]
    /// Servers whose services couldn't be asked, and why.
    public var problems: [String: CatalogUnavailable]

    public init(query: String, found: [String: TracksideCatalogSearch] = [:], problems: [String: CatalogUnavailable] = [:]) {
        self.query = query
        self.found = found
        self.problems = problems
    }

    public var isEmpty: Bool { found.values.allSatisfy(\.isEmpty) }
}

/// A service's row of picks on one of your servers, with the service it comes from.
public struct RecommendationShelf: Identifiable, Sendable, Hashable {
    public let serverID: String
    public let service: TracksideCatalogService
    public var shelf: TracksideCatalogShelf

    /// Unique across servers, and the same for as long as the service keeps the row.
    public var id: String { "\(serverID)/\(shelf.id)" }

    public init(serverID: String, service: TracksideCatalogService, shelf: TracksideCatalogShelf) {
        self.serverID = serverID
        self.service = service
        self.shelf = shelf
    }

    /// The rows Play shows, as Apple's apps choose them: none that is the service's own
    /// recently played or mostly repeats Play's Recently Played, without the albums Recently
    /// Played already holds, and at most `perService` rows from each service.
    /// - Parameter recent: Recently Played's albums, each as ``albumKey(title:artist:)`` makes it.
    public static func shown(_ shelves: [RecommendationShelf], recent: Set<String>, perService: Int = 3) -> [RecommendationShelf] {
        func repeats(_ pick: TracksideCatalogPick) -> Bool {
            switch pick {
            case .album(let album): recent.contains(albumKey(title: album.name, artist: album.artist ?? ""))
            case .track(let track): track.album.map { recent.contains(albumKey(title: $0, artist: track.artistLine)) } ?? false
            case .artist, .playlist, .radio: false
            }
        }
        var counts: [String: Int] = [:]
        return shelves.compactMap { row -> RecommendationShelf? in
            let items = row.shelf.items
            let kept = items.filter { !repeats($0) }
            guard !kept.isEmpty, (items.count - kept.count) * 2 < items.count,
                  !row.shelf.title.localizedLowercase.contains("recently played")
            else { return nil }
            let key = "\(row.serverID)/\(row.service.id)"
            let count = counts[key, default: 0]
            counts[key] = count + 1
            guard count < perService else { return nil }
            var shown = row
            shown.shelf.items = kept
            return shown
        }
    }

    /// An album as Recently Played and the picks are matched: its title and artist, folded.
    public static func albumKey(title: String, artist: String) -> String {
        StatsCalculator.folded(title) + "\u{1F}" + StatsCalculator.folded(artist)
    }
}

/// The music services on every Trackside server that has them, for search, their pages and
/// playing. Shown only while `/me` says this user has them, so an older server shows nothing.
///
/// Apple Music is played natively on iPhone and Mac, so a server's Apple Music service is left
/// out here rather than offered twice.
@MainActor
@Observable
public final class StreamingCatalog {
    /// Each server's services, in the server's order, without Apple Music. A server without
    /// services isn't here.
    public private(set) var services: [String: [TracksideCatalogService]] = [:]
    /// Whether each server reaches its services now.
    public private(set) var states: [String: TracksideSpeakerList.State] = [:]
    /// What each server lets this device play through its relay.
    public private(set) var playback: [String: TracksideMe.Catalog] = [:]
    public private(set) var serverNames: [String: String] = [:]
    /// Each server's rows of the services' own picks, as last read. Nothing is asked until
    /// Play first wants them.
    public private(set) var picks: [String: [TracksideCatalogShelf]] = [:]

    @ObservationIgnored private var clients: [String: any CatalogService] = [:]
    @ObservationIgnored private var refreshes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var picksRead: [String: PicksRead] = [:]
    @ObservationIgnored private var picksAsking: Set<String> = []
    /// Reads on their way, which a second load waits for rather than returning empty-handed.
    @ObservationIgnored private var picksReads: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var picksRetries: [String: Task<Void, Never>] = [:]

    /// When a server's picks were read, and when it may be asked again.
    private struct PicksRead {
        var at: Date?
        /// Set by the server's Retry-After, when it's busy or can't reach its services.
        var notBefore = Date.distantPast
        /// Asked once more after a partial answer, so a slow service isn't asked forever.
        var retriedPartial = false
    }

    /// How long a server's picks are shown before Play asks for them again.
    nonisolated static let picksLast: TimeInterval = 20 * 60
    /// The server keeps a partial answer briefly; asked again after that, once.
    nonisolated static let partialRetry = Duration.seconds(12)
    /// Picks asked for in each row: a shelf's worth to scroll through.
    nonisolated static let picksPerShelf = 20
    @ObservationIgnored private let hidesNativeService: Bool

    public init(hidesNativeService: Bool = true) {
        self.hidesNativeService = hidesNativeService
    }

    // MARK: - Servers

    /// Starts offering a server's services, once `/me` says this user has them.
    public func attach(serverID: String, name: String, service: any CatalogService, features: TracksideMe.Catalog) {
        clients[serverID] = service
        playback[serverID] = features
        serverNames[serverID] = name
        if states[serverID] == nil { states[serverID] = .connecting }
        refresh(serverID)
    }

    /// Stops offering them: the server was removed, signed out, or no longer has them.
    public func detach(serverID: String) {
        clients[serverID] = nil
        refreshes.removeValue(forKey: serverID)?.cancel()
        picksRetries.removeValue(forKey: serverID)?.cancel()
        picksRead[serverID] = nil
        picksAsking.remove(serverID)
        picks[serverID] = nil
        services[serverID] = nil
        states[serverID] = nil
        playback[serverID] = nil
        serverNames[serverID] = nil
    }

    public func isAttached(_ serverID: String) -> Bool { clients[serverID] != nil }

    /// Reads a server's services again, one read at a time.
    public func refresh(_ serverID: String) {
        guard let client = clients[serverID], refreshes[serverID] == nil else { return }
        refreshes[serverID] = Task { [weak self] in
            let answer = try? await client.catalogServices()
            guard let self else { return }
            refreshes[serverID] = nil
            guard clients[serverID] != nil else { return }
            guard let answer else {
                // Kept as they were: the server will say when they change.
                if services[serverID] == nil { states[serverID] = .unavailable }
                return
            }
            let shown = answer.services.filter { !(hidesNativeService && $0.isNativeOnApple) }
            if services[serverID] != shown {
                // A service signed in or added has picks of its own: the next visit asks.
                if services[serverID] != nil { picksRead[serverID]?.at = nil }
                services[serverID] = shown
            }
            if states[serverID] != answer.state { states[serverID] = answer.state }
            // Play's picks are ready by the time it shows them; a fresh read is kept a while.
            if answer.state == .ok, shown.contains(where: \.isSignedIn) {
                await loadRecommendations()
            }
        }
    }

    /// A server's event: its services' own are kept; the rest are ignored.
    public func handle(_ event: TracksideEvent, from serverID: String) {
        guard clients[serverID] != nil else { return }
        switch event {
        case .hello:
            // An event saying the services changed may have been missed.
            picksRead[serverID]?.at = nil
            refresh(serverID)
        case .catalogServices:
            refresh(serverID)
            // The server dropped its picks with the change: fresh ones, if Play has had some.
            if picksRead[serverID] != nil {
                picksRead[serverID] = PicksRead()
                Task { await readPicks(from: [serverID]) }
            }
        case .speakers(let state):
            // The services go and come with the speakers: both are reached the same way.
            if states[serverID] != state.state { states[serverID] = state.state }
            if state.state == .ok { refresh(serverID) }
        default:
            break
        }
    }

    // MARK: - What shows

    /// Whether any server has a service to offer.
    public var hasServices: Bool { services.values.contains { !$0.isEmpty } }

    /// The servers with services, in a steady order.
    public var serverIDs: [String] {
        services.keys.filter { !(services[$0] ?? []).isEmpty }.sorted {
            (serverNames[$0] ?? $0).localizedStandardCompare(serverNames[$1] ?? $1) == .orderedAscending
        }
    }

    /// Every service that can be searched now, server by server, in each server's order.
    public var searchable: [SearchableService] {
        serverIDs.flatMap { serverID in
            (services[serverID] ?? []).filter(\.isSearchable).map { SearchableService(address: CatalogServiceAddress(serverID: serverID, serviceID: $0.id), service: $0) }
        }
    }

    public func service(_ address: CatalogServiceAddress) -> TracksideCatalogService? {
        services[address.serverID]?.first { $0.id == address.serviceID }
    }

    /// Whether the server's services are out of reach for now.
    public func isUnavailable(_ serverID: String) -> Bool {
        states[serverID] == .unavailable
    }

    /// Whether this device can play a server's services itself.
    public func canPlayHere(_ serverID: String) -> Bool {
        playback[serverID]?.relay == true
    }

    public func client(for serverID: String) -> (any CatalogService)? { clients[serverID] }

    // MARK: - Asking

    /// Searches the services on every server that has them, or only the ones in `only`.
    /// Asked off the main actor, each server at once; a server that fails is said so, never
    /// the whole search.
    public func search(_ query: String, only: Set<CatalogServiceAddress>? = nil, limit: Int = 20) async -> CatalogSearchAnswer {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CatalogSearchAnswer(query: query) }
        var asks: [(serverID: String, client: any CatalogService, serviceIDs: [String], name: String?)] = []
        for serverID in serverIDs {
            guard let client = clients[serverID] else { continue }
            let chosen = (services[serverID] ?? []).filter { service in
                service.isSearchable && (only?.contains(CatalogServiceAddress(serverID: serverID, serviceID: service.id)) ?? true)
            }
            guard !chosen.isEmpty else { continue }
            asks.append((serverID: serverID, client: client, serviceIDs: chosen.map(\.id), name: chosen.count == 1 ? chosen.first?.name : nil))
        }
        return await Self.ask(asks, query: trimmed, original: query, limit: limit)
    }

    @concurrent
    nonisolated private static func ask(_ asks: [(serverID: String, client: any CatalogService, serviceIDs: [String], name: String?)], query: String, original: String, limit: Int) async -> CatalogSearchAnswer {
        await withTaskGroup(of: (String, Result<TracksideCatalogSearch, CatalogUnavailable>).self) { group in
            for ask in asks {
                group.addTask {
                    do {
                        return (ask.serverID, .success(try await ask.client.searchCatalog(query, types: TracksideClient.CatalogType.standard, services: ask.serviceIDs, limit: limit)))
                    } catch {
                        return (ask.serverID, .failure(CatalogUnavailable.from(error, service: ask.name)))
                    }
                }
            }
            var answer = CatalogSearchAnswer(query: original)
            for await (serverID, result) in group {
                switch result {
                case .success(let found):
                    if found.isUnavailable {
                        answer.problems[serverID] = .unreachable
                    } else {
                        answer.found[serverID] = found
                    }
                case .failure(let problem):
                    answer.problems[serverID] = problem
                }
            }
            return answer
        }
    }

    // MARK: - Picks

    /// Reads the services' picks from each server whose are missing or older than
    /// ``picksLast``, every server at once and off the main actor. Carries on if the caller
    /// is cancelled, so leaving Play doesn't waste an answer on its way.
    public func loadRecommendations() async {
        await readsOnTheirWay()
        let now = Date.now
        let due = serverIDs.filter { serverID in
            guard clients[serverID] != nil, !picksAsking.contains(serverID),
                  services[serverID]?.contains(where: \.isSignedIn) == true
            else { return false }
            let read = picksRead[serverID] ?? PicksRead()
            return now >= read.notBefore && (read.at.map { now.timeIntervalSince($0) > Self.picksLast } ?? true)
        }
        if !due.isEmpty {
            let id = UUID()
            picksReads[id] = Task {
                await readPicks(from: due)
                picksReads[id] = nil
            }
        }
        // This load's read, and any another load began while this one waited.
        await readsOnTheirWay()
    }

    /// Waits for every read of the picks on its way, those begun meanwhile too.
    private func readsOnTheirWay() async {
        while let read = picksReads.values.first { await read.value }
    }

    /// The services' rows, server by server in a steady order, each with its service, from
    /// the servers `includes` lets through. A row from a service not shown here, Apple Music
    /// or one signed out since, is left out.
    public func recommendationShelves(includes: (String) -> Bool = { _ in true }) -> [RecommendationShelf] {
        serverIDs.filter(includes).flatMap { serverID in
            let shown = services[serverID] ?? []
            return (picks[serverID] ?? []).compactMap { shelf in
                shown.first { $0.id == shelf.serviceID && $0.isSignedIn }.map { RecommendationShelf(serverID: serverID, service: $0, shelf: shelf) }
            }
        }
    }

    private func readPicks(from serverIDs: [String]) async {
        let asks = serverIDs.compactMap { serverID in clients[serverID].map { (serverID: serverID, client: $0) } }.filter { !picksAsking.contains($0.serverID) }
        guard !asks.isEmpty else { return }
        picksAsking.formUnion(asks.map(\.serverID))
        for (serverID, result) in await Self.askPicks(asks) {
            take(result, from: serverID)
        }
    }

    @concurrent
    nonisolated private static func askPicks(_ asks: [(serverID: String, client: any CatalogService)]) async -> [(String, Result<TracksideCatalogRecommendations, any Error>)] {
        await withTaskGroup(of: (String, Result<TracksideCatalogRecommendations, any Error>).self) { group in
            for ask in asks {
                group.addTask {
                    do {
                        return (ask.serverID, .success(try await ask.client.catalogRecommendations(services: [], limit: picksPerShelf)))
                    } catch {
                        return (ask.serverID, .failure(error))
                    }
                }
            }
            var answers: [(String, Result<TracksideCatalogRecommendations, any Error>)] = []
            for await answer in group { answers.append(answer) }
            return answers
        }
    }

    private func take(_ result: Result<TracksideCatalogRecommendations, any Error>, from serverID: String) {
        picksAsking.remove(serverID)
        guard clients[serverID] != nil else { return }
        var read = picksRead[serverID] ?? PicksRead()
        switch result {
        case .success(let answer):
            let shelves = answer.shelves.filter { !$0.items.isEmpty }
            if picks[serverID] != shelves { picks[serverID] = shelves }
            read.at = .now
            if answer.isComplete {
                read.retriedPartial = false
            } else if !read.retriedPartial {
                read.retriedPartial = true
                retryPicks(serverID)
            }
        case .failure(let error):
            switch error {
            case TracksideError.notFound, TracksideError.featureUnavailable:
                // No picks on this server, or for this account: nothing until something changes.
                picks[serverID] = nil
                read.at = .now
            case TracksideError.unavailable(_, let retryAfter):
                read.notBefore = .now.addingTimeInterval(retryAfter ?? 10)
            case TracksideError.rateLimited(let retryAfter):
                read.notBefore = .now.addingTimeInterval(retryAfter ?? 30)
            default:
                // Offline or refused: what was shown stays, and the next visit asks again.
                break
            }
        }
        picksRead[serverID] = read
    }

    private func retryPicks(_ serverID: String) {
        picksRetries[serverID]?.cancel()
        picksRetries[serverID] = Task { [weak self] in
            try? await Task.sleep(for: Self.partialRetry)
            guard !Task.isCancelled, let self else { return }
            picksRetries[serverID] = nil
            await readPicks(from: [serverID])
        }
    }

    // MARK: - Pages

    /// An item's page, from the server whose listing gave its ref.
    public func item(_ ref: String, on serverID: String, cursor: String? = nil) async throws -> TracksideCatalogItem {
        guard let client = clients[serverID] else { throw TracksideError.featureUnavailable }
        return try await client.catalogItem(ref, cursor: cursor, limit: nil)
    }

    /// What's saved on a service, where it says it has a library.
    public func library(of address: CatalogServiceAddress, kind: TracksideCatalogLibraryPage.Kind = .playlist, cursor: String? = nil) async throws -> TracksideCatalogLibraryPage {
        guard let client = clients[address.serverID], service(address)?.can(.library) == true else { throw TracksideError.featureUnavailable }
        return try await client.catalogLibrary(service: address.serviceID, kind: kind, cursor: cursor, limit: 100)
    }
}
