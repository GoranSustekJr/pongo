import PhotosUI
import PongoCore
import SwiftUI

extension AppModel {
    func playlists(_ kind: PlaylistKind) async -> [UserPlaylist] {
        (try? await kind == .online ? database.onlinePlaylists() : database.localPlaylists()) ?? []
    }

    func trackCount(_ kind: PlaylistKind, _ id: Int) async -> Int {
        (try? await kind == .online ? database.onlineTrackCount(id) : database.localTrackCount(id)) ?? 0
    }

    /// Creates a playlist, unless one with [title] exists, and returns its ID.
    func createPlaylist(_ kind: PlaylistKind, title: String, cover: Data?) async -> Int? {
        let title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        guard !(await playlists(kind)).contains(where: { $0.title == title }) else {
            messages.show(L10n.playlistnamealreadyexists, systemImage: "exclamationmark.triangle", isError: true)
            return nil
        }
        let id =
            kind == .online
            ? try? await database.createOnlinePlaylist(title, cover: cover)
            : try? await database.createLocalPlaylist(title, cover: cover)
        libraryChanged()
        return id
    }
}

/// The user's playlists: of [kind], or all of them when it's `nil`, with
/// downloaded ones marked, those followed from friends, and importing.
struct UserPlaylistsView: View {
    @Environment(AppModel.self) private var model
    let kind: PlaylistKind?
    @State private var playlists: [Entry] = []
    @State private var counts: [String: Int] = [:]
    @State private var followedCount = 0
    @State private var loaded = false
    @State private var creating: PlaylistKind?
    @State private var deleting: Entry?

    struct Entry: Identifiable, Hashable {
        var kind: PlaylistKind
        var playlist: UserPlaylist
        var id: String { "\(kind)-\(playlist.id)" }
    }

    private var kinds: [PlaylistKind] { kind.map { [$0] } ?? [.online, .offline] }

    var body: some View {
        List {
            if kind == nil, model.auth.isSignedIn, followedCount > 0 {
                Section {
                    NavigationLink(value: Route.followedPlaylists) {
                        GroupedRow(systemImage: "heart.text.square.fill", title: L10n.followedplaylists) {
                            Text("\(followedCount)").font(.system(size: 15)).foregroundStyle(.secondary)
                        }
                    }
                    .groupedRowBackground()
                }
            }
            Section {
                ForEach(playlists) { entry in
                    NavigationLink(value: Route.userPlaylist(entry.kind, entry.playlist)) {
                        HStack(spacing: 14) {
                            CoverImage(data: entry.playlist.cover).frame(width: 60, height: 60).coverShape(10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.playlist.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                                HStack(spacing: 4) {
                                    // Offline playlists live on this device only; downloaded ones play without the server
                                    if (kind == nil && entry.kind == .offline)
                                        || (entry.kind == .online && model.downloadedPlaylists.contains(entry.playlist.id))
                                    {
                                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.pongoTeal)
                                    }
                                    Text("\(counts[entry.id] ?? 0) \(L10n.plustracks)")
                                    if entry.playlist.isShared {
                                        Text("·")
                                        Image(systemName: "person.2.fill").foregroundStyle(Color.pongoTeal)
                                        Text(entry.playlist.members.map(\.name).formatted(.list(type: .and)))
                                            .lineLimit(1)
                                    }
                                }
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .groupedRowBackground()
                    .swipeActions {
                        Button(
                            entry.playlist.isShared ? L10n.leaveplaylist : L10n.delete,
                            systemImage: entry.playlist.isShared ? "rectangle.portrait.and.arrow.right" : "trash",
                            role: .destructive
                        ) { deleting = entry }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .pongoBackground()
        .overlay {
            if loaded && playlists.isEmpty {
                VStack(spacing: 16) {
                    EmptyMessage(systemImage: "music.note.list", title: L10n.createnewplaylistnow)
                    Button(L10n.newplaylist, systemImage: "plus") { creating = kind ?? .online }
                        .buttonStyle(.glassProminent)
                        .tint(.pongoTeal)
                }
            }
        }
        .navigationTitle(kind == .online ? L10n.onlineplaylists : kind == .offline ? L10n.offlineplaylists : L10n.playlists)
        .toolbar {
            if let kind {
                Button(L10n.newplaylist, systemImage: "plus") { creating = kind }
            } else {
                Menu {
                    Button(L10n.newplaylist, systemImage: "music.note.list") { creating = .online }
                    Button(L10n.newplaylistlocal, systemImage: "arrow.down.circle") { creating = .offline }
                    Divider()
                    NavigationLink(value: Route.importPlaylists) {
                        Label(L10n.importplaylists, systemImage: "square.and.arrow.down.on.square")
                    }
                } label: {
                    Label(L10n.newplaylist, systemImage: "plus")
                }
            }
        }
        .sheet(item: $creating) { kind in
            NavigationStack {
                PlaylistCreateForm(kind: kind, initialCover: nil) { _ in creating = nil }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(L10n.cancel) { creating = nil } }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            deleting?.playlist.isShared == true ? L10n.leaveplaylist : L10n.removeplaylist,
            isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
            titleVisibility: .visible, presenting: deleting
        ) { entry in
            Button(entry.playlist.isShared ? L10n.leaveplaylist : L10n.delete, role: .destructive) {
                Task { await delete(entry) }
            }
        } message: { entry in
            if entry.playlist.isShared { Text(L10n.leaveplaylistbody) }
        }
        .task(id: model.libraryRevision) {
            var entries: [Entry] = []
            for kind in kinds {
                entries += await model.playlists(kind).map { Entry(kind: kind, playlist: $0) }
            }
            playlists = entries
            for entry in entries {
                counts[entry.id] = await model.trackCount(entry.kind, entry.playlist.id)
            }
            loaded = true
            if kind == nil, model.auth.isSignedIn, let followed = try? await model.social.followedPlaylists() {
                followedCount = followed.count
            }
        }
    }

    private func delete(_ entry: Entry) async {
        if entry.kind == .online {
            try? await model.database.deleteOnlinePlaylist(entry.playlist.id)
            model.downloadedPlaylists.remove(entry.playlist.id)
        } else {
            try? await model.database.deleteLocalPlaylist(entry.playlist.id)
        }
        model.libraryChanged()
    }
}

/// One of the user's playlists: plays its shown tracks, and edits its title,
/// cover, order and which tracks are hidden.
struct UserPlaylistView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kind: PlaylistKind
    @State var playlist: UserPlaylist
    @State private var tracks: [Track] = []
    @State private var hidden: [String: Bool] = [:]
    @State private var offlineDurations: [String: Int] = [:]
    @State private var availability = TrackAvailability()
    @State private var loaded = false
    @State private var editing = false
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var pickingCover = false
    @State private var pickedCover: PhotosPickerItem?
    @State private var confirmDelete = false
    @State private var confirmRemoveDownload = false
    @State private var removing: Track?
    @State private var query = ""
    /// Shows only the tracks that aren't on the server.
    @State private var onlyMissing = false
    @State private var preparing = false
    /// Whether the playlist shows on the user's profile.
    @State private var shared = false
    /// Shows who's in the playlist, or whom to share it with.
    @State private var sharing = false
    /// In a shared playlist, who added each song.
    @State private var addedBy: [String: String] = [:]

    init(kind: PlaylistKind, playlist: UserPlaylist) {
        self.kind = kind
        _playlist = State(initialValue: playlist)
    }

    private var collectionID: String {
        kind == .online ? "online.playlist:\(playlist.id)" : "local.playlist:\(playlist.id)"
    }

    private var shown: [Track] { tracks.filter { hidden[$0.id] != true } }

    /// The tracks the search and the missing filter leave.
    private var visible: [Track] {
        let notOnServer = onlyMissing ? Set(missing) : []
        return tracks.filter { (!onlyMissing || notOnServer.contains($0.id)) && $0.matches(query) }
    }

    var body: some View {
        CollectionScreen(
            title: playlist.title,
            subtitle: "\(shown.count) \(L10n.plustracks)"
                + (kind == .online && model.downloadedPlaylists.contains(playlist.id) ? " · \(L10n.downloaded)" : "")
                + (playlist.isShared
                    ? " · \(L10n.sharedwith) \(playlist.members.map(\.name).formatted(.list(type: .and)))" : ""),
            coverData: playlist.cover
        ) {
            PlayShuffleBar(collectionID: collectionID, canShuffle: shown.count > missing.count) {
                await play(index: 0)
            } shuffle: {
                await play(shuffle: true)
            }
            .disabled(shown.isEmpty)
        } content: {
            if loaded && tracks.isEmpty {
                EmptyMessage(systemImage: "music.note", title: L10n.notracks).padding(.top, 30)
            } else {
                let notOnServer = missing
                VStack(spacing: 12) {
                    if !notOnServer.isEmpty {
                        ServerMissingBanner(
                            missing: notOnServer.count,
                            failed: notOnServer.filter { availability.failed[$0] != nil }.count,
                            onlyMissing: $onlyMissing, preparing: preparing
                        ) {
                            Task { await prepareMissing() }
                        }
                    }
                    if tracks.count > 1 { TrackSearchField(text: $query) }
                }
                .padding(.horizontal, 15)
                if visible.isEmpty {
                    EmptyMessage(systemImage: "magnifyingglass", title: L10n.noresults).padding(.top, 30)
                }
                let listed = visible
                TrackList(
                    tracks: listed, collectionID: collectionID, missing: Set(notOnServer), hidden: hidden,
                    explainsMissing: true, failed: availability.failed,
                    showsAlbum: kind == .online, addedBy: addedBy, remove: { removing = $0 }
                ) { index in
                    let track = listed[index]
                    guard let position = shown.firstIndex(of: track) else { return }
                    Task {
                        await model.player.playCollectionTrack(
                            collectionID: collectionID, stid: track.id, index: position
                        ) { await play(index: position) }
                    }
                }
            }
        } actions: {
            Button(L10n.edit, systemImage: "checklist") { editing = true }
                .disabled(tracks.isEmpty)
            Button(L10n.changename, systemImage: "pencil") {
                newTitle = playlist.title
                renaming = true
            }
            Button(L10n.taptochange, systemImage: "photo") { pickingCover = true }
            if kind == .online, model.auth.isSignedIn {
                Button(
                    playlist.isShared ? L10n.peopleinplaylist : L10n.editwithfriends,
                    systemImage: playlist.isShared ? "person.2.fill" : "person.2.badge.plus"
                ) {
                    sharing = true
                }
            }
            if kind == .online, model.auth.isSignedIn {
                Button(
                    shared ? L10n.hidefromprofile : L10n.showonprofile,
                    systemImage: shared ? "person.crop.circle.badge.xmark" : "person.crop.circle.badge.checkmark"
                ) {
                    Task { await setShared(!shared) }
                }
            }
            if kind == .online, !tracks.isEmpty {
                if model.downloadedPlaylists.contains(playlist.id) {
                    Button(L10n.removedownload, systemImage: "arrow.down.circle.dotted", role: .destructive) {
                        confirmRemoveDownload = true
                    }
                } else {
                    Button(L10n.download, systemImage: "arrow.down.circle") {
                        Task { await model.downloadPlaylist(playlist, tracks: tracks) }
                    }
                }
            }
            Divider()
            if playlist.isShared {
                Button(L10n.leaveplaylist, systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    confirmDelete = true
                }
            } else {
                Button(L10n.delete, systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        }
        .sheet(isPresented: $sharing) {
            SharedPlaylistSheet(playlist: playlist) { confirmDelete = true }
        }
        .sheet(isPresented: $editing) {
            TrackEditor(
                title: playlist.title, tracks: tracks, hidden: hidden, missing: Set(missing), reorder: saveOrder
            ) { selected, finish in
                ConfirmButton(
                    title: L10n.removefromplaylist, systemImage: "trash", question: L10n.removetracksfromplaylist,
                    message: L10n.removeselectedfromplaylist
                ) {
                    Task {
                        await remove(selected)
                        finish()
                    }
                }
                Spacer()
                Button(L10n.hide, systemImage: "eye.slash") {
                    Task {
                        await setHidden(selected, true)
                        finish()
                    }
                }
                Button(L10n.show, systemImage: "eye") {
                    Task {
                        await setHidden(selected, false)
                        finish()
                    }
                }
                Button(L10n.addtoplaylist, systemImage: "music.note.list") {
                    finish()
                    Task { await model.addToPlaylist(selected, kind: kind) }
                }
            }
        }
        .alert(L10n.changename, isPresented: $renaming) {
            TextField(L10n.playlistname, text: $newTitle)
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.change) { Task { await rename() } }
        }
        .confirmationDialog(
            playlist.isShared ? L10n.leaveplaylist : L10n.removeplaylist, isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(playlist.isShared ? L10n.leaveplaylist : L10n.delete, role: .destructive) {
                Task { await deletePlaylist() }
            }
        } message: {
            if playlist.isShared { Text(L10n.leaveplaylistbody) }
        }
        .confirmationDialog(L10n.removedownload, isPresented: $confirmRemoveDownload, titleVisibility: .visible) {
            Button(L10n.removedownload, role: .destructive) {
                Task { await model.removeDownload(of: playlist, tracks: tracks) }
            }
        } message: {
            Text(L10n.removedownloadbody)
        }
        .confirmationDialog(
            L10n.removetracksfromplaylist, isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
            titleVisibility: .visible, presenting: removing
        ) { track in
            Button(L10n.removefromplaylist, role: .destructive) { Task { await remove([track]) } }
        } message: { track in
            Text(track.name)
        }
        .photosPicker(isPresented: $pickingCover, selection: $pickedCover, matching: .images)
        .onChange(of: pickedCover) { Task { await setCover() } }
        .task(id: model.libraryRevision) { await load() }
        // A shared playlist shows what friends changed since the last sync
        .task { if playlist.isShared { await model.sync.sync() } }
        .onChange(of: missing.isEmpty) { if missing.isEmpty { onlyMissing = false } }
    }

    /// Has the server download the tracks it doesn't have, then follows
    /// along until they stop arriving.
    private func prepareMissing() async {
        guard !preparing else { return }
        preparing = true
        defer { preparing = false }
        await model.prepareOnServer(missing) {
            guard let found = try? await model.catalog.availability(tracks.map(\.id)) else { return nil }
            availability = found
            return missing.count
        }
    }

    /// Shows the playlist on the user's profile, or hides it again.
    private func setShared(_ value: Bool) async {
        do {
            let key = try await model.database.onlinePlaylistSyncID(playlist.id)
            try await model.social.share(key, value)
            shared = value
            model.messages.show(value ? L10n.nowonprofile : L10n.offprofile, systemImage: value ? "person.2.fill" : "lock")
            // Syncs a playlist that has never synced, so friends can open it
            model.libraryChanged()
        } catch {
            model.messages.show(L10n.serverunreachable, systemImage: "exclamationmark.triangle", isError: true)
        }
    }

    private var missing: [String] {
        guard kind == .online else { return [] }
        let known = availability.durations.merging(model.player.fetchedDurations) { first, _ in first }
        return shown.map(\.id).filter { known[$0] == nil }
    }

    private func load() async {
        let database = model.database
        if kind == .online {
            // A sync may have renamed it, changed who's in it, or taken it away
            if let fresh = try? await database.onlinePlaylists() {
                guard let current = fresh.first(where: { $0.id == playlist.id }) else {
                    if loaded { dismiss() }
                    return
                }
                playlist = current
            }
            let entries = (try? await database.onlineTracks(playlist.id)) ?? []
            addedBy = model.addedByNames(playlist, entries)
            tracks = entries.map(\.track)
            hidden = Dictionary(entries.map { ($0.stid, $0.hidden) }) { first, _ in first }
            if !tracks.isEmpty, let found = try? await model.catalog.availability(tracks.map(\.id)) {
                availability = found
            }
            // Songs another device added to a downloaded playlist download here too
            let playlist = playlist
            let tracks = tracks
            Task { await model.keepDownloaded(playlist, tracks: tracks) }
            if model.auth.isSignedIn, let key = try? await database.onlinePlaylistSyncID(playlist.id),
                let account = try? await model.social.account()
            {
                shared = account.shared.contains(key)
            }
        } else {
            let downloads = (try? await database.localTracks(playlist.id)) ?? []
            tracks = downloads.map(\.track)
            hidden = Dictionary(downloads.map { ($0.track.id, $0.hidden) }) { first, _ in first }
            offlineDurations = Dictionary(downloads.map { ($0.track.id, $0.durationMilliseconds) }) { first, _ in first }
        }
        loaded = true
    }

    private func play(index: Int? = nil, shuffle: Bool = false) async {
        if kind == .online {
            let durations = availability.durations.merging(model.player.fetchedDurations) { first, _ in first }
            // Shuffle plays what the server has; the rest would hold it up
            let notOnServer = Set(missing)
            let tracks = shuffle ? shown.filter { !notOnServer.contains($0.id) } : shown
            if shuffle, !notOnServer.isEmpty {
                model.messages.show(L10n.shuffleleavesout, systemImage: "shuffle")
            }
            await model.player.playOnline(collectionID, tracks, durations: durations, index: index, shuffle: shuffle)
            if shuffle { model.suggestSongs(for: collectionID, trackCount: shown.count) }
        } else {
            model.player.playOffline(collectionID, shown, durations: offlineDurations, index: index, shuffle: shuffle)
        }
    }

    private func saveOrder(_ ordered: [Track]) async {
        if kind == .online {
            let entries = ordered.map { OnlinePlaylistTrack(opid: playlist.id, track: $0, hidden: hidden[$0.id] ?? false) }
            try? await model.database.reorderOnlineTracks(playlist.id, entries)
        } else {
            try? await model.database.reorderLocalTracks(playlist.id, ordered.map(\.id))
        }
        model.libraryChanged()
    }

    private func setHidden(_ selected: [Track], _ value: Bool) async {
        let stids = selected.map(\.id)
        if kind == .online {
            try? await model.database.setOnlineTracksHidden(playlist.id, stids, hidden: value)
        } else {
            try? await model.database.setLocalTracksHidden(playlist.id, stids, hidden: value)
        }
        model.libraryChanged()
    }

    private func remove(_ selected: [Track]) async {
        let stids = selected.map(\.id)
        if kind == .online {
            try? await model.database.removeOnlineTracks(playlist.id, stids)
        } else {
            try? await model.database.removeLocalTracks(playlist.id, stids)
        }
        model.libraryChanged()
    }

    private func rename() async {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, title != playlist.title else { return }
        guard !(await model.playlists(kind)).contains(where: { $0.title == title }) else {
            model.messages.show(L10n.playlistnamealreadyexists, systemImage: "exclamationmark.triangle", isError: true)
            return
        }
        if kind == .online {
            try? await model.database.renameOnlinePlaylist(playlist.id, title)
        } else {
            try? await model.database.renameLocalPlaylist(playlist.id, title)
        }
        playlist.title = title
        model.libraryChanged()
    }

    private func setCover() async {
        guard let data = try? await pickedCover?.loadTransferable(type: Data.self),
            let cover = PlatformImage(data: data)?.squareThumbnail(side: 600)
        else { return }
        if kind == .online {
            try? await model.database.setOnlinePlaylistCover(playlist.id, cover)
        } else {
            try? await model.database.setLocalPlaylistCover(playlist.id, cover)
        }
        playlist.cover = cover
        model.libraryChanged()
    }

    private func deletePlaylist() async {
        if model.player.current?.collectionID == collectionID { model.player.halt() }
        if kind == .online {
            try? await model.database.deleteOnlinePlaylist(playlist.id)
            model.downloadedPlaylists.remove(playlist.id)
        } else {
            try? await model.database.deleteLocalPlaylist(playlist.id)
        }
        model.libraryChanged()
        dismiss()
    }
}

extension PlatformImage {
    /// The image cropped to a square of [side] points as JPEG, small enough
    /// to sync.
    func squareThumbnail(side: CGFloat) -> Data? {
        let scale = side / min(size.width, size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let frame = CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height)
        #if os(macOS)
            guard let source = platformCGImage,
                let context = CGContext(
                    data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            context.interpolationQuality = .high
            context.draw(source, in: frame)
            return context.makeImage().flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
            }
        #else
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                draw(in: frame)
            }
            return image.jpegData(compressionQuality: 0.8)
        #endif
    }
}

/// A new playlist's cover and name. The cover starts as [initialCover] and a
/// tap picks a photo instead.
struct PlaylistCreateForm: View {
    @Environment(AppModel.self) private var model
    let kind: PlaylistKind
    var initialCover: URL?
    /// Called with the new playlist's ID once it's created.
    var created: (Int) async -> Void

    @State private var title = ""
    @State private var cover: Data?
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var pickingPhoto = false
    @State private var working = false
    /// Friends to share the new playlist with.
    @State private var friends: Set<String> = []
    @State private var pickingFriends = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 22) {
            Button {
                pickingPhoto = true
            } label: {
                Group {
                    if let cover {
                        CoverImage(data: cover)
                    } else {
                        CoverImage(url: initialCover, placeholder: "photo.badge.plus")
                    }
                }
                .frame(width: 170, height: 170)
                .coverShape(16)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular, in: .circle)
                        .padding(8)
                }
                .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
            }
            .buttonStyle(.press)
            TextField(L10n.playlistname, text: $title)
                .font(.system(size: 20, weight: .semibold))
                .multilineTextAlignment(.center)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { Task { await create() } }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 30)
            if kind == .online, model.auth.isSignedIn {
                Button {
                    pickingFriends = true
                } label: {
                    Label(
                        friends.isEmpty ? L10n.editwithfriends : "\(L10n.sharedwith) \(friends.count)",
                        systemImage: friends.isEmpty ? "person.2.badge.plus" : "person.2.fill"
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .tint(friends.isEmpty ? .primary : .pongoTeal)
            }
            Button {
                Task { await create() }
            } label: {
                Group {
                    if working { ProgressView() } else { Text(L10n.create) }
                }
                .font(.headline)
                .frame(maxWidth: 220)
            }
            .buttonStyle(.glassProminent)
            .tint(.pongoTeal)
            .controlSize(.large)
            .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || working)
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity)
        .navigationTitle(L10n.createnewplaylist)
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $pickingPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) {
            Task {
                guard let data = try? await pickedPhoto?.loadTransferable(type: Data.self) else { return }
                cover = PlatformImage(data: data)?.squareThumbnail(side: 600)
            }
        }
        .sheet(isPresented: $pickingFriends) {
            NavigationStack {
                List {
                    Section {
                        Text(L10n.collabhint).font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    Section(L10n.pickfriends) { FriendPicker(selected: $friends) }
                }
                .navigationTitle(L10n.editwithfriends)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(L10n.done) { pickingFriends = false } }
                }
            }
            .presentationDetents([.medium, .large])
            #if os(macOS)
                .frame(minWidth: 400, minHeight: 420)
            #endif
        }
        .onAppear { focused = true }
    }

    private func create() async {
        guard !working else { return }
        working = true
        defer { working = false }
        var data = cover
        if data == nil, let initialCover {
            data = await ImagePipeline.shared.image(for: initialCover)?.squareThumbnail(side: 300)
        }
        guard let id = await model.createPlaylist(kind, title: title, cover: data) else { return }
        if !friends.isEmpty, let playlist = await model.playlists(.online).first(where: { $0.id == id }) {
            _ = await model.sharePlaylist(playlist, with: Array(friends))
        }
        await created(id)
    }
}

/// Adds tracks to one of the user's playlists or a new one, like the Flutter
/// app's playlist handler: the tracks on top, then the playlists, with a
/// bookmark on those that hold them already.
struct PlaylistPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: PlaylistRequest
    @State private var playlists: [UserPlaylist] = []
    @State private var contents: [Int: Set<String>] = [:]
    @State private var creating = false
    @State private var working = false

    var body: some View {
        NavigationStack {
            Group {
                if creating {
                    PlaylistCreateForm(kind: request.kind, initialCover: request.tracks.first?.coverURL(size: 300)) { id in
                        await add(to: id)
                    }
                } else {
                    list
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) {
                        if creating && !request.creating { creating = false } else { dismiss() }
                    }
                }
                if working {
                    ToolbarItem(placement: .confirmationAction) { ProgressView() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.thinMaterial)
        .interactiveDismissDisabled(working)
        .onAppear { creating = request.creating }
        .task { await load() }
    }

    private var list: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    CoverImage(url: request.tracks.first?.coverURL(size: 150)).frame(width: 56, height: 56).coverShape(8)
                    VStack(alignment: .leading, spacing: 2) {
                        if request.tracks.count == 1, let track = request.tracks.first {
                            Text(track.name).font(.headline).lineLimit(1)
                            Text(track.artistNames).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        } else {
                            Text("\(request.tracks.count) \(L10n.plustracks)").font(.headline)
                            Text(L10n.selectedtracks).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
            Section {
                Button {
                    withAnimation(.snappy) { creating = true }
                } label: {
                    GroupedRow(systemImage: "plus.circle.fill", title: L10n.createnewplaylist)
                }
                .foregroundStyle(.primary)
            }
            Section(request.kind == .online ? L10n.onlineplaylists : L10n.offlineplaylists) {
                ForEach(playlists) { playlist in
                    let holdsAll = request.tracks.allSatisfy { contents[playlist.id]?.contains($0.id) == true }
                    Button {
                        Task { await add(to: playlist.id) }
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(data: playlist.cover).frame(width: 48, height: 48).coverShape(8)
                            Text(playlist.title).foregroundStyle(.primary).lineLimit(1)
                            Spacer()
                            if holdsAll {
                                Image(systemName: "bookmark.fill").foregroundStyle(Color.pongoTeal)
                                    .accessibilityLabel(L10n.alreadyinplaylist)
                            }
                        }
                    }
                    .disabled(working)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(L10n.addtoplaylist)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func load() async {
        let database = model.database
        playlists = await model.playlists(request.kind)
        for playlist in playlists {
            if request.kind == .online {
                contents[playlist.id] = Set(((try? await database.onlineTracks(playlist.id)) ?? []).map(\.stid))
            } else {
                contents[playlist.id] = Set(((try? await database.localTracks(playlist.id)) ?? []).map(\.track.id))
            }
        }
    }

    /// Adds the tracks to the playlist with [id]. An offline playlist's
    /// tracks download in the background, where the pages showing them follow
    /// along, so the picker closes right away.
    private func add(to id: Int) async {
        let model = model
        let request = request
        if request.kind == .offline, !request.toDownload.isEmpty {
            Task { await model.addTracks(request.tracks, kind: request.kind, toDownload: request.toDownload, to: id) }
            dismiss()
            return
        }
        working = true
        defer { working = false }
        await model.addTracks(request.tracks, kind: request.kind, toDownload: [], to: id)
        dismiss()
    }
}

/// Says how many of a playlist's songs aren't on the server, which keeps
/// them from shuffling, and offers to show them and to download them there.
struct ServerMissingBanner: View {
    var missing: Int
    var failed: Int
    @Binding var onlyMissing: Bool
    var preparing: Bool
    var prepare: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(missing) \(L10n.songsnotonserver)").font(.system(size: 15, weight: .semibold))
                    if failed > 0 {
                        Text("\(failed) \(L10n.songsfailed)").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.red)
                        Text(L10n.failedhint).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: failed > 0 ? "exclamationmark.triangle.fill" : "icloud.slash")
                    .foregroundStyle(failed > 0 ? .red : .orange)
            }
            HStack(spacing: 10) {
                Button(onlyMissing ? L10n.showallsongs : L10n.shownotonserver) {
                    withAnimation(.smooth(duration: 0.25)) { onlyMissing.toggle() }
                }
                Button(action: prepare) {
                    HStack(spacing: 6) {
                        if preparing { ProgressView().controlSize(.small) }
                        Text(L10n.getonserver)
                    }
                }
                .disabled(preparing)
            }
            .font(.system(size: 14, weight: .semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .pongoGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
