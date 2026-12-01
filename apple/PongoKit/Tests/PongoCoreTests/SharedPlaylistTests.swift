import Foundation
import Testing

@testable import PongoCore

@Suite struct SharedPlaylistTests {
    private func track(_ stid: String, by: String? = nil) -> JSONValue {
        var entry: [String: JSONValue] = [
            "stid": .string(stid), "title": .string("Song \(stid)"), "artists": .string("[]"), "image": .null,
            "album": .null, "hidden": .bool(false),
        ]
        if let by { entry["added_by"] = .string(by) }
        return .object(entry)
    }

    @Test func aSharedPlaylistSyncsBackAsItCame() async throws {
        let database = try Database()
        let key = SyncKey(kind: "online_playlist", key: "abc")
        let data: [String: JSONValue] = [
            "title": "Trip", "cover": .null, "tracks": [track("1"), track("2", by: "IVO12345")],
            "collab": ["rev": 4, "members": [["code": "ANA12345", "name": "Ana", "picture": .null]]],
        ]
        try await database.apply(key, data)
        let stored = try await database.item(key).data
        #expect(stored == data)
        let playlists = try await database.onlinePlaylists()
        let playlist = try #require(playlists.first)
        #expect(playlist.isShared && playlist.members.map(\.name) == ["Ana"])
        var tracks = try await database.onlineTracks(playlist.id)
        #expect(tracks.map(\.addedBy) == [nil, "IVO12345"])
        // Reordering keeps who added each song
        let reversed = try await database.onlineTracks(playlist.id).reversed().map {
            OnlinePlaylistTrack(opid: playlist.id, track: $0.track)
        }
        try await database.reorderOnlineTracks(playlist.id, reversed)
        tracks = try await database.onlineTracks(playlist.id)
        #expect(tracks.map(\.addedBy) == ["IVO12345", nil])
    }

    @Test func anOrdinaryPlaylistSyncsWithoutTheNewFields() async throws {
        let database = try Database()
        let id = try await database.createOnlinePlaylist("Mine", cover: nil)
        try await database.addOnlineTrack(OnlinePlaylistTrack(opid: id, stid: "1", title: "A", artists: [], album: nil, image: nil))
        let key = try await database.onlinePlaylistSyncID(id)
        let item = try await database.item(SyncKey(kind: "online_playlist", key: key))
        let data = try #require(item.data)
        #expect(data["collab"] == nil)
        #expect(data["tracks"]?.array?.first?["added_by"] == nil)
        let mine = try await database.onlinePlaylists()
        #expect(mine.first?.isShared == false)
    }
}
