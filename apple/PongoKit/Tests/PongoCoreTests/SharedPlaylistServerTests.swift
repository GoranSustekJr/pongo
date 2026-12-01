import Foundation
import Testing

@testable import PongoCore

/// Shared playlists through the real sync code against a running server,
/// when PONGO_E2E_SERVER and the tokens ANA_A1, ANA_A2 and IVO_I1 are set
/// (users ana and ivo, friend codes ANA23456 and IVO23456).
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["PONGO_E2E_SERVER"] != nil))
struct SharedPlaylistServerTests {
    final class Tokens: SessionTokens {
        let token: String
        init(_ token: String) { self.token = token }
        func accessToken() async -> String? { token }
        func refreshSession() async -> Bool { false }
        func accountDisabled() async {}
    }

    struct Device {
        let database: Database
        let sync: LibrarySync
        let social: SocialRepository
        let tokens: Tokens

        @MainActor init(_ name: String) throws {
            let env = ProcessInfo.processInfo.environment
            let client = APIClient(config: AppConfig(serverURL: env["PONGO_E2E_SERVER"]!, googleClientID: ""))
            tokens = Tokens(env[name]!)
            client.tokens = tokens
            database = try Database()
            sync = LibrarySync(client: client, store: database, sources: [database])
            social = SocialRepository(client: client)
        }

        func playlist() async throws -> UserPlaylist? { try await database.onlinePlaylists().first }
        func songs() async throws -> [String] {
            guard let playlist = try await playlist() else { return [] }
            return try await database.onlineTracks(playlist.id).map(\.stid)
        }
    }

    private func song(_ opid: Int, _ stid: String) -> OnlinePlaylistTrack {
        OnlinePlaylistTrack(opid: opid, stid: stid, title: "Song \(stid)", artists: [], album: nil, image: nil)
    }

    @Test func friendsEditTogetherOnAllDevices() async throws {
        let ana1 = try Device("ANA_A1"), ana2 = try Device("ANA_A2"), ivo = try Device("IVO_I1")
        for device in [ana1, ana2, ivo] { await device.sync.start() }

        let id = try await ana1.database.createOnlinePlaylist("Road trip", cover: nil)
        _ = try await ana1.database.addOnlineTracks(id, [song(id, "1"), song(id, "2")])
        await ana1.sync.sync()
        let key = try await ana1.database.onlinePlaylistSyncID(id)
        let data = try #require(try await ana1.database.item(SyncKey(kind: "online_playlist", key: key)).data)
        let shared = try await ana1.social.sharePlaylist(key, data: data, with: ["IVO23456"])
        try await ana1.database.apply(SyncKey(kind: "online_playlist", key: key), shared)
        await ana1.sync.sync()

        await ivo.sync.sync()
        await ana2.sync.sync()
        #expect(try await ivo.songs() == ["1", "2"])
        #expect(try await ana2.songs() == ["1", "2"])
        #expect(try await ivo.playlist()?.members.map(\.name) == ["Ana", "Ivo"])

        // At the same time: Ivo adds 3, Ana on her second device removes 1
        let ivoID = try #require(try await ivo.playlist()).id
        try await ivo.database.addOnlineTrack(song(ivoID, "3"))
        let ana2ID = try #require(try await ana2.playlist()).id
        try await ana2.database.removeOnlineTracks(ana2ID, ["1"])
        await ivo.sync.sync()
        await ana2.sync.sync()
        for _ in 0..<2 {
            for device in [ana1, ana2, ivo] { await device.sync.sync() }
        }
        for device in [ana1, ana2, ivo] {
            #expect(try await device.songs() == ["2", "3"])
        }
        let added = try await ana1.database.onlineTracks(try #require(try await ana1.playlist()).id).map(\.addedBy)
        #expect(added == [nil, "IVO23456"])

        // Settled: another round changes nothing
        let revisions = [ana1.sync.revision, ana2.sync.revision, ivo.sync.revision]
        for device in [ana1, ana2, ivo] { await device.sync.sync() }
        #expect([ana1.sync.revision, ana2.sync.revision, ivo.sync.revision] == revisions)

        // Ana renames it; Ivo sees it
        try await ana1.database.renameOnlinePlaylist(try #require(try await ana1.playlist()).id, "Summer")
        await ana1.sync.sync()
        await ivo.sync.sync()
        #expect(try await ivo.playlist()?.title == "Summer")

        // Ivo leaves by deleting it; Ana keeps it alone
        try await ivo.database.deleteOnlinePlaylist(ivoID)
        await ivo.sync.sync()
        await ana1.sync.sync()
        await ana2.sync.sync()
        #expect(try await ivo.playlist() == nil)
        #expect(try await ana2.playlist()?.members.map(\.name) == ["Ana"])
        #expect(try await ana2.songs() == ["2", "3"])
        for device in [ana1, ana2, ivo] { device.sync.stop() }
    }
}
