import PongoCore
import SwiftUI

extension AppModel {
    /// Shares online playlist [playlist] with the friends with [codes], or adds
    /// them to it if it's shared already. Returns whether it worked.
    func sharePlaylist(_ playlist: UserPlaylist, with codes: [String]) async -> Bool {
        let database = database
        do {
            let key = try await database.onlinePlaylistSyncID(playlist.id)
            let item = try await database.item(SyncKey(kind: "online_playlist", key: key))
            guard let data = item.data else { return false }
            let shared = try await social.sharePlaylist(key, data: data, with: codes)
            // Shows right away; the next sync confirms it
            try await database.apply(SyncKey(kind: "online_playlist", key: key), shared)
            libraryChanged()
            return true
        } catch {
            messages.show(L10n.sharefailed, systemImage: "exclamationmark.triangle", isError: true)
            return false
        }
    }

    /// Takes [person] out of shared playlist [playlist]; it leaves their library.
    func removeFromSharedPlaylist(_ playlist: UserPlaylist, _ person: Person) async -> Bool {
        do {
            let key = try await database.onlinePlaylistSyncID(playlist.id)
            try await social.leavePlaylist(key, removing: person.code)
            await sync.sync()
            return true
        } catch {
            messages.show(L10n.serverunreachable, systemImage: "exclamationmark.triangle", isError: true)
            return false
        }
    }

    /// The names of the people who added songs to a shared playlist, by their
    /// friend codes.
    func addedByNames(_ playlist: UserPlaylist, _ entries: [OnlinePlaylistTrack]) -> [String: String] {
        guard playlist.isShared else { return [:] }
        let names = Dictionary(playlist.members.map { ($0.code, $0.name) }) { first, _ in first }
        var result: [String: String] = [:]
        for entry in entries {
            if let code = entry.addedBy, let name = names[code], !name.isEmpty { result[entry.stid] = name }
        }
        return result
    }
}

/// Overlapping pictures of the people in a shared playlist.
struct MemberFaces: View {
    var members: [Person]
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(members.prefix(5)) { person in
                Avatar(url: person.picture, size: size)
                    .overlay(Circle().stroke(.background, lineWidth: 1.5))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(L10n.sharedwith) \(members.map(\.name).formatted(.list(type: .and)))")
    }
}

/// The user's friends, whom they follow or who follow them, to tick the ones
/// to share a playlist with. Those in [excluded] aren't listed.
struct FriendPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selected: Set<String>
    var excluded: Set<String> = []
    @State private var friends: [Person] = []
    @State private var loaded = false

    var body: some View {
        let shown = friends.filter { !excluded.contains($0.code) }
        Group {
            if loaded && shown.isEmpty {
                Text(friends.isEmpty ? L10n.nofriendstoshare : L10n.noresults)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            }
            ForEach(shown) { person in
                let on = selected.contains(person.code)
                Button {
                    if on { selected.remove(person.code) } else { selected.insert(person.code) }
                    Haptics.tap()
                } label: {
                    HStack(spacing: 12) {
                        Avatar(url: person.picture, size: 36)
                        Text(person.name).font(.system(size: 16, weight: .medium)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                            .foregroundStyle(on ? Color.pongoTeal : .secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.tappable)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .task {
            friends = (try? await model.social.friends()) ?? []
            loaded = true
        }
    }
}

/// Who's in a shared playlist, adding friends to it and taking people out;
/// for a playlist that isn't shared yet, choosing whom to share it with.
struct SharedPlaylistSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let playlist: UserPlaylist
    /// Called when the user wants to leave the playlist.
    var leave: () -> Void
    @State private var selected: Set<String> = []
    @State private var myCode: String?
    @State private var working = false
    @State private var removing: Person?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label {
                        Text(L10n.collabhint).font(.system(size: 14)).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "person.2.fill").foregroundStyle(Color.pongoTeal)
                    }
                }
                if playlist.isShared {
                    Section(L10n.peopleinplaylist) {
                        ForEach(playlist.members) { person in
                            HStack(spacing: 12) {
                                Avatar(url: person.picture, size: 36)
                                Text(person.code == myCode ? "\(person.name) (\(L10n.you))" : person.name)
                                    .font(.system(size: 16, weight: .medium)).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if person.code != myCode, myCode != nil {
                                    Button(L10n.removeperson, role: .destructive) { removing = person }
                                        .buttonStyle(.borderless)
                                        .font(.system(size: 14, weight: .semibold))
                                }
                            }
                        }
                    }
                }
                Section(playlist.isShared ? L10n.addfriends : L10n.pickfriends) {
                    FriendPicker(selected: $selected, excluded: Set(playlist.members.map(\.code)))
                }
                if playlist.isShared {
                    Section {
                        Button(L10n.leaveplaylist, systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            dismiss()
                            leave()
                        }
                    }
                }
            }
            .navigationTitle(playlist.isShared ? L10n.sharedplaylist : L10n.editwithfriends)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.done) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button(playlist.isShared ? L10n.addfriends : L10n.sharecode) {
                            Task { await share() }
                        }
                        .disabled(selected.isEmpty)
                    }
                }
            }
            .confirmationDialog(
                L10n.removeperson, isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
                titleVisibility: .visible, presenting: removing
            ) { person in
                Button("\(L10n.removeperson) \(person.name)", role: .destructive) {
                    Task {
                        working = true
                        if await model.removeFromSharedPlaylist(playlist, person) { dismiss() }
                        working = false
                    }
                }
            } message: { _ in
                Text(L10n.removepersonbody)
            }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 460)
        #endif
        .task { myCode = (try? await model.social.account())?.person.code }
    }

    private func share() async {
        working = true
        defer { working = false }
        let names = selected
        if await model.sharePlaylist(playlist, with: Array(names)) {
            Haptics.tap()
            model.messages.show(L10n.nowsharedwith, systemImage: "person.2.fill")
            dismiss()
        }
    }
}
