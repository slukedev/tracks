import Foundation
import TracksCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Your servers' speakers in the main player, as Spotify Connect shows a speaker: the music
/// goes there from here, the player shows and controls it there, and it comes back here from
/// where it's got to.
extension AppModel {
    var speakers: SpeakersStore { yourMusic.servers.speakers }

    /// The speaker the player shows, while it has a song or one is on its way there. A speaker
    /// out of reach stays, so the player can say so, rather than vanish mid-song.
    var controlledSpeakerNow: TracksideSpeaker? {
        guard let controlledSpeaker, let speaker = speakers.speaker(controlledSpeaker) else { return nil }
        return speaker.hasSong || speakers.isConnecting(controlledSpeaker) ? speaker : nil
    }

    /// Shows and controls a speaker's song in the main player.
    func control(speaker address: SpeakerAddress) {
        controlledSpeaker = address
    }

    /// Sends what's playing here to a speaker, from where it's got to, with Up Next after it.
    /// This device stops once the server takes it, and carries on if it doesn't start there.
    /// - Returns: whether the server took it.
    @discardableResult
    func sendMusic(to address: SpeakerAddress) async -> Bool {
        // The relay's queue moves as the server keeps it, services' tracks and all.
        if let moved = await moveRelay(to: address) { return moved }
        guard let current = player.current else { return false }
        let tracks = [current] + player.upNext
        let items = tracks.map { Self.speakerItem(for: $0, on: address.serverID) }
        let context = player.context.map(Self.speakerContext)
        guard let request = SpeakerCast.request(items: items, position: player.playbackTime, repeatMode: speakerRepeat, context: context) else {
            speakers.say(.notPlayable, about: address)
            return false
        }
        let showing = TracksideSpeaker.NowPlaying(
            title: current.title,
            artist: current.artistName,
            album: current.albumTitle,
            durationMS: current.duration.map { Int($0 * 1_000) },
            origin: .queue,
            songKey: current.songIdentity
        )
        let wasPlaying = player.isPlaying
        speakerRouting.refused = nil
        resumesAfterFailedCast = nil
        guard await speakers.cast(request, showing: showing, to: address) else { return false }
        if player.isPlaying { player.togglePlayPause() }
        resumesAfterFailedCast = wasPlaying ? address : nil
        controlledSpeaker = address
        return true
    }

    /// A queue sent to a speaker didn't start: the player is this device's again, and plays
    /// on if it was playing.
    func castFailed(on address: SpeakerAddress) {
        if controlledSpeaker == address { controlledSpeaker = nil }
        if let message = speakers.problem(for: address)?.message { player.confirm(message) }
        if let refused = speakerRouting.refused, refused.address == address, refused.sentAt.timeIntervalSinceNow > -60 {
            // A queue sent straight there, which never started here.
            speakerRouting.refused = nil
            player.play(refused.request, from: refused.context, shuffled: refused.shuffled)
        } else if resumesAfterFailedCast == address {
            resumesAfterFailedCast = nil
            if !player.isPlaying, player.hasQueue { player.togglePlayPause() }
        }
    }

    /// Plays here what a speaker is playing, from where it's got to, and stops it there. Only
    /// songs in your server's library come: they play from the server as any of its songs do.
    /// - Returns: whether it could.
    func playHere(from address: SpeakerAddress) async -> Bool {
        guard let speaker = speakers.speaker(address), let playing = speaker.nowPlaying else { return false }
        var queue: TracksideSpeakerQueue?
        if speaker.can(.queue) { queue = try? await speakers.queue(of: address) }
        // A queue with a service's track in it comes here through the relay, as it is.
        if let moved = await moveToRelay(from: address, queue: queue) { return moved }
        guard let catalog = yourMusic.servers.catalogs[address.serverID], !catalog.isEmpty else { return false }
        let wanted = [playing.songID] + (queue?.upNext.map(\.songID) ?? [])
        let tracks = await Self.libraryTracks(wanted, in: catalog, serverID: address.serverID)
        guard let first = tracks.first, first.0 == 0 else { return false }
        resumesAfterFailedCast = nil
        // This device is chosen now, so what starts here stays here.
        if controlledSpeaker == address { controlledSpeaker = nil }
        switchSource(to: .yourMusic)
        await player.start(.local(tracks.map { $0.1 }, startingAt: 0), from: .songs(String(localized: "From \(speaker.name)")))
        if let position = speakers.position(of: address, at: .now), position > 3 {
            for _ in 0..<20 where player.status != .playing {
                try? await Task.sleep(for: .milliseconds(250))
            }
            player.seek(to: position)
        }
        if speakers.speaker(address)?.can(.stop) == true {
            speakers.perform(.stop, on: address)
        } else if speakers.speaker(address)?.can(.pause) == true {
            speakers.perform(.pause, on: address)
        }
        return true
    }

    /// The songs found in a server's library, with where each was in the list asked for.
    /// Looked up off the main actor: a big library takes a moment to index.
    @concurrent
    nonisolated private static func libraryTracks(_ songIDs: [String?], in catalog: [LocalTrack], serverID: String) async -> [(Int, LocalTrack)] {
        var byID: [String: LocalTrack] = [:]
        byID.reserveCapacity(catalog.count)
        for track in catalog {
            if case .server(let owner, let songID) = track.origin, owner == serverID { byID[songID] = track }
        }
        return songIDs.enumerated().compactMap { index, id in
            id.flatMap { byID[$0] }.map { (index, $0) }
        }
    }

    /// What a song in the queue here is to a speaker on `serverID`: one of that server's own
    /// songs. Anything else can't be sent there yet.
    static func speakerItem(for track: PlayerTrack, on serverID: String) -> TracksideSpeakerPlayRequest.Item? {
        guard let local = track.local, !UnownedSong.isUnowned(local),
              case .server(let owner, let songID) = local.origin, owner == serverID
        else { return nil }
        return .song(songID)
    }

    private static func speakerContext(_ context: PlayContext) -> TracksideSpeaker.Context {
        let kind: TracksideSpeaker.Context.Kind = switch context.kind {
        case .station: .station
        case .mix, .endless: .mix
        case .album: .album
        case .playlist: .playlist
        case .artist: .artist
        case .songs: .other
        }
        return TracksideSpeaker.Context(kind: kind, name: context.title)
    }

    private var speakerRepeat: TracksideSpeaker.Repeat {
        switch player.repeatMode {
        case .off: .off
        case .all: .all
        case .one: .one
        }
    }

    /// A speaker's song, as the player draws it.
    func speakerTrack(_ speaker: TracksideSpeaker, on serverID: String) -> PlayerTrack {
        let playing = speaker.nowPlaying
        let title = playing?.title ?? ""
        let artist = playing?.artist ?? ""
        let artwork = playing?.artworkID.flatMap { id in yourMusic.servers.tracksideClient(for: serverID)?.artworkURL(id: id).absoluteString }
        return PlayerTrack(
            id: "speaker.\(serverID).\(speaker.id).\(playing?.itemID ?? SongIdentity.key(title: title, artistName: artist))",
            title: title,
            artistName: artist,
            albumTitle: playing?.album,
            cover: .url(artwork, seed: playing?.album ?? (title.isEmpty ? speaker.name : title)),
            duration: playing?.duration,
            isExplicit: false,
            song: nil
        )
    }
}

/// The chosen speaker as the model keeps it: its idle clock, and plays on their way there.
struct SpeakerRouting {
    var choice: SpeakerChoice?
    /// What was last written to the defaults, so a playing speaker isn't saved on every change.
    var saved: SpeakerChoice?
    /// Which look at the speaker is current: an older one's change is let go.
    var watch = 0
    var idleRelease: Task<Void, Never>?
    var following: Task<Void, Never>?
    /// A queue sent straight to a speaker, played here if it doesn't start there.
    var refused: (address: SpeakerAddress, request: PlayRequest, context: PlayContext, shuffled: Bool, sentAt: Date)?
}

/// A speaker picked in Devices or Play On gets everything played after it: new queues go
/// straight there, and music started here some other way moves there as it starts. What its
/// server can't play plays here, and this device is chosen again. See ``SpeakerChoice``.
extension AppModel {
    private static let speakerChoiceKey = "chosenSpeaker"

    /// Wires the player to the chosen speaker, and brings back the one chosen before Tracks closed.
    func connectSpeakers() {
        speakers.onCastFailed = { [weak self] address in
            self?.castFailed(on: address)
        }
        player.playOnChosenSpeaker = { [weak self] request, context, shuffled in
            await self?.playOnChosenSpeaker(request, from: context, shuffled: shuffled) ?? false
        }
        guard !isDemoLaunch, let saved = SpeakerChoice.load(from: .standard, forKey: Self.speakerChoiceKey, at: .now) else { return }
        speakerRouting.choice = saved
        speakerRouting.saved = saved
        controlledSpeaker = saved.address
        reviewSpeakerChoice()
    }

    /// Called as ``controlledSpeaker`` changes: another speaker is a new choice, nil is this device.
    func speakerChosen() {
        guard controlledSpeaker != speakerRouting.choice?.address else { return }
        speakerRouting.choice = controlledSpeaker.map { SpeakerChoice($0, at: .now) }
        speakerRouting.refused = nil
        speakerRouting.following?.cancel()
        speakerRouting.following = nil
        keepSpeakerChoice()
        reviewSpeakerChoice()
    }

    /// Follows the chosen speaker on its server, keeping its idle clock, and lets it go once
    /// it's gone or nothing has played on it for long enough.
    private func reviewSpeakerChoice() {
        speakerRouting.idleRelease?.cancel()
        speakerRouting.idleRelease = nil
        speakerRouting.watch += 1
        guard let choice = speakerRouting.choice else { return }
        let watch = speakerRouting.watch
        let address = choice.address
        let sighting = withObservationTracking {
            SpeakerChoice.sighting(
                of: address,
                on: speakers.board(address.serverID),
                serverIsKnown: isDemoLaunch || yourMusic.servers.servers.contains { $0.id == address.serverID }
            )
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.speakerRouting.watch == watch else { return }
                self.reviewSpeakerChoice()
            }
        }
        let next = choice.seen(sighting, at: .now)
        speakerRouting.choice = next
        keepSpeakerChoice()
        guard let next else {
            if controlledSpeaker == address { controlledSpeaker = nil }
            return
        }
        guard let release = next.releaseDate else { return }
        speakerRouting.idleRelease = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, release.timeIntervalSinceNow) + 1))
            guard !Task.isCancelled, let self, self.speakerRouting.watch == watch else { return }
            self.reviewSpeakerChoice()
        }
    }

    /// Saves the choice for after a restart: at once when it changes, and at most once a
    /// minute while it plays.
    private func keepSpeakerChoice() {
        guard !isDemoLaunch else { return }
        let choice = speakerRouting.choice
        if let choice {
            if let saved = speakerRouting.saved, saved.address == choice.address, saved.isPlaying == choice.isPlaying,
               abs(choice.playedAt.timeIntervalSince(saved.playedAt)) < 60 {
                return
            }
            choice.save(to: .standard, forKey: Self.speakerChoiceKey)
        } else {
            guard speakerRouting.saved != nil else { return }
            SpeakerChoice.forget(in: .standard, forKey: Self.speakerChoiceKey)
        }
        speakerRouting.saved = choice
    }

    /// Music started playing here: with a speaker chosen, it moves there once it's under way.
    func musicStartedHere() {
        guard let address = controlledSpeaker else { return }
        // Music started with Tracks away, in the car say, is meant for here.
        guard isInFront else {
            controlledSpeaker = nil
            return
        }
        guard speakerRouting.following == nil, !speakers.isConnecting(address) else { return }
        speakerRouting.following = Task { [weak self] in
            guard let self else { return }
            defer { speakerRouting.following = nil }
            // What's starting moves, not the song it replaces.
            for _ in 0..<20 where player.status != .playing {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, controlledSpeaker == address, player.status == .playing else { return }
            let known = speakers.speaker(address) != nil
            guard !(await sendMusic(to: address)), controlledSpeaker == address else { return }
            // It can't go there: it carries on here, which is chosen again.
            letGo(of: address, saying: known ? nil : .serverUnreachable)
        }
    }

    /// A new queue for the chosen speaker, sent there instead of starting here.
    /// - Returns: whether it went there. False plays it here.
    private func playOnChosenSpeaker(_ request: PlayRequest, from context: PlayContext, shuffled: Bool) async -> Bool {
        // The song left paused when Tracks closed starts here, from where it was, then moves.
        guard let address = controlledSpeaker, player.waitingSession == nil else { return false }
        guard isInFront else {
            controlledSpeaker = nil
            return false
        }
        let queued: (request: TracksideSpeakerPlayRequest, showing: TracksideSpeaker.NowPlaying)
        switch speakerQueue(for: request, from: context, shuffled: shuffled, on: address.serverID) {
        case .later:
            return false
        case .cannot:
            letGo(of: address, saying: .notPlayable)
            return false
        case .queue(let request, let showing):
            queued = (request, showing)
        }
        guard speakers.speaker(address) != nil else {
            letGo(of: address, saying: .serverUnreachable)
            return false
        }
        speakerRouting.refused = nil
        resumesAfterFailedCast = nil
        // A refusal says why and chooses this device again, as it plays here.
        guard await speakers.cast(queued.request, showing: queued.showing, to: address) else {
            if controlledSpeaker == address { controlledSpeaker = nil }
            return false
        }
        if player.isPlaying { player.togglePlayPause() }
        speakerRouting.refused = (address, request, context, shuffled, .now)
        if case .relay(let queue) = request, !queue.pending.isEmpty {
            // The songs still to come join the speaker's queue once found, as they would here.
            Task { [weak self] in
                guard let self else { return }
                let entries = await relayEntries(for: queue.pending, on: queue.serverID).compactMap(\.self)
                guard !entries.isEmpty, controlledSpeaker == address else { return }
                await speakers.add(entries.map(\.item), to: address)
            }
        }
        return true
    }

    private enum SpeakerQueue {
        /// Can't tell until it's found here, as with songs from the history: it starts here,
        /// and moves as it starts.
        case later
        /// Nothing in it plays on the speaker's server: Apple Music, files on this device.
        case cannot
        case queue(TracksideSpeakerPlayRequest, TracksideSpeaker.NowPlaying)
    }

    private func speakerQueue(for request: PlayRequest, from context: PlayContext, shuffled: Bool, on serverID: String) -> SpeakerQueue {
        switch request {
        case .local(let tracks, let start):
            guard !tracks.isEmpty else { return .later }
            let items = tracks.map { RelayEntry($0, on: serverID)?.item }
            let begin = shuffled ? Int.random(in: tracks.indices) : start
            guard let built = SpeakerChoice.queue(items, startingAt: begin, shuffled: shuffled, repeatMode: speakerRepeat, context: Self.speakerContext(context)) else { return .cannot }
            let first = tracks[built.first]
            return .queue(built.request, TracksideSpeaker.NowPlaying(
                title: first.title,
                artist: first.artist,
                album: first.album,
                durationMS: first.duration.map { Int($0 * 1_000) },
                origin: .queue,
                songKey: SongIdentity.key(title: first.title, artistName: first.artist)
            ))
        case .relay(let queue):
            guard !queue.entries.isEmpty else { return .later }
            guard queue.serverID == serverID else { return .cannot }
            let begin = shuffled ? Int.random(in: queue.entries.indices) : queue.start
            guard let built = SpeakerChoice.queue(queue.entries.map(\.item), startingAt: begin, shuffled: shuffled, position: queue.position, repeatMode: speakerRepeat, context: queue.context ?? Self.speakerContext(context)) else { return .cannot }
            let first = queue.entries[built.first]
            let (songID, ref): (String?, String?) = switch first.item {
            case .song(let id): (id, nil)
            case .ref(let ref): (nil, ref)
            }
            return .queue(built.request, TracksideSpeaker.NowPlaying(
                title: first.title,
                artist: first.artist,
                album: first.album,
                artworkID: first.artworkID,
                durationMS: first.duration.map { Int($0 * 1_000) },
                origin: .queue,
                songID: songID,
                ref: ref,
                serviceID: first.serviceID,
                songKey: SongIdentity.key(title: first.title, artistName: first.artist)
            ))
        case .history:
            return .later
        case .songs, .station, .album, .playlist, .demoStation:
            return .cannot
        }
    }

    /// This device is chosen again, for music that can't play on the speaker. What the speaker
    /// had on stops, so the two don't play at once.
    private func letGo(of address: SpeakerAddress, saying reason: SpeakerProblem.Reason?) {
        if let reason {
            speakers.say(reason, about: address)
            if let message = speakers.problem(for: address)?.message { player.confirm(message) }
        }
        if let speaker = speakers.speaker(address), speaker.isPlaying, speaker.can(.pause) {
            speakers.perform(.pause, on: address)
        }
        if controlledSpeaker == address { controlledSpeaker = nil }
    }

    /// Whether music started now is meant for the chosen speaker: started in Tracks itself,
    /// not from the car, the Lock Screen, media keys or Siri while it's away.
    private var isInFront: Bool {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes
        return SpeakerChoice.follows(
            appIsInFront: scenes.contains { $0.session.role == .windowApplication && $0.activationState == .foregroundActive },
            carIsConnected: scenes.contains { $0.session.role == .carTemplateApplication }
        )
        #else
        // The menu bar's player is Tracks in use too, though it doesn't bring the app forward.
        return SpeakerChoice.follows(appIsInFront: NSApp.isActive || NSApp.keyWindow != nil, carIsConnected: false)
        #endif
    }
}
