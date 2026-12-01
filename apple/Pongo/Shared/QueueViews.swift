import PongoCore
import SwiftUI

/// The queue filling the player behind its controls, in sections: the
/// tracks played, folded away; those the user queued next (the one playing
/// shows in the controls);
/// the rest of the collection it was started from, which shuffling reorders;
/// and the tracks added after it, such as by a mix. A tap plays an entry, holding one lifts it to reorder,
/// swiping moves it up or removes it, and editing selects entries to remove
/// or download.
struct QueuePanel: View {
    @Environment(AppModel.self) private var model
    /// Space the player's controls take at the bottom.
    var bottomInset: CGFloat

    @State private var editing = false
    @State private var selection: Set<UUID> = []
    @State private var confirmHalt = false
    @State private var showsPlayed = false

    #if os(macOS)
        /// The song being dragged to another place, which a Mac's list can't
        /// do itself across the queue's parts.
        @State private var drag: QueueDrag?
        @State private var dragGeometry = DragGeometry()
        @State private var dwell: Task<Void, Never>?
        @State private var autoscroll: Task<Void, Never>?
        @State private var scroll = ScrollPosition()
        @GestureState private var pressing = false
    #endif

    private typealias Entry = QueueEntry

    var body: some View {
        let parts = QueueParts(model.player.queue)
        ScrollViewReader { proxy in
            entryList(parts)
            .scrollIndicators(.hidden)
            #if os(iOS)
                .contentMargins(.top, 84, for: .scrollContent)
                // Entries fade out before they reach the buttons on top, so none show behind them
                .mask {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 62)
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
                        Color.black
                    }
                }
                // The last entry scrolls up clear of the player's controls
                .contentMargins(.bottom, bottomInset + 70, for: .scrollContent)
            #else
                .contentMargins(.top, 4, for: .scrollContent)
                .contentMargins(.bottom, bottomInset + 20, for: .scrollContent)
            #endif
            .ignoresSafeArea(edges: .bottom)
            .onAppear {
                // Opens at what plays next, with what played folded away above it
                if let next = parts.upcoming.first {
                    proxy.scrollTo(next.item.id, anchor: UnitPoint(x: 0.5, y: 0.15))
                }
            }

        }
        #if os(iOS)
            .overlay(alignment: .top) { bar }
        #else
            // On a Mac the buttons get a row of their own, which the list starts below
            .safeAreaInset(edge: .top, spacing: 0) { bar.padding(.bottom, 10) }
        #endif
        #if os(iOS)
            .sheet(isPresented: Binding { model.showsListenTogether } set: { model.showsListenTogether = $0 }) {
                ListenTogetherView()
            }
        #endif
        .alert(L10n.haltmusicplayer, isPresented: $confirmHalt) {
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.halt, role: .destructive) { model.player.halt() }
        } message: {
            Text(L10n.haltmusicplayerbody)
        }
        .animation(.snappy, value: editing)
        .animation(.snappy, value: showsPlayed)
        .animation(.snappy, value: model.player.queue.items.map(\.id))
    }

    // MARK: - Sections

    /// The queue's entries: in a list on an iPhone, which reorders them
    /// within their part; on a Mac in a stack whose rows drag between parts.
    @ViewBuilder private func entryList(_ parts: QueueParts) -> some View {
        #if os(iOS)
            List {
                if model.listening.isActive {
                    listeningBanner
                        .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 6, trailing: 15))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .moveDisabled(true)
                }
                if !parts.played.isEmpty {
                    playedToggle(count: parts.played.count)
                    if showsPlayed { rows(parts.played, base: 0, dimmed: true) }
                }
                ForEach(shownParts(parts, dragging: false), id: \.self) { part in
                    partHeader(part, parts)
                    rows(parts[part], base: parts.base(of: part), dimmed: false)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        #else
            dragList(parts)
        #endif
    }

    private var listeningBanner: some View {
        VStack(spacing: 6) {
            ListeningBanner { model.showsListenTogether = true }
            if model.listening.state == .live { SessionActions() }
            if model.listening.isHost, !model.listening.suggestions.isEmpty { SuggestionsList() }
        }
    }

    /// The parts after the current entry that show: those holding entries,
    /// the collection's while a mix fills it, and while dragging, the songs
    /// queued next too, so one can go there.
    private func shownParts(_ parts: QueueParts, dragging: Bool) -> [QueuePart] {
        QueuePart.allCases.filter { part in
            switch part {
            case .queued: dragging || !parts.queued.isEmpty
            case .collection: !parts.collection.isEmpty || (parts.added.isEmpty && model.player.isMixing)
            case .added: !parts.added.isEmpty
            }
        }
    }

    @ViewBuilder private func partHeader(_ part: QueuePart, _ parts: QueueParts) -> some View {
        switch part {
        case .queued:
            header(L10n.nextinqueue) {
                EmptyView()
            } trailing: {
                if !parts.queued.isEmpty {
                    Button(L10n.clear) {
                        Haptics.tap()
                        model.player.remove(at: parts.queued.map(\.index))
                    }
                }
            }
        case .collection:
            header(L10n.upnext) { QueueSummary(upcoming: parts.upcoming) }
        case .added:
            header(L10n.afterthat) {
                if parts.collection.isEmpty {
                    QueueSummary(upcoming: parts.queued + parts.added)
                } else {
                    Text(L10n.afterthatdetail)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }

    private func header(
        _ title: String, @ViewBuilder subtitle: () -> some View = { EmptyView() },
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                subtitle()
            }
            Spacer()
            trailing()
                .font(.system(size: 15, weight: .semibold))
                .tint(model.nowPlaying.accent)
        }
        .foregroundStyle(.white)
        .padding(.top, 14)
        .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 4, trailing: 15))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .moveDisabled(true)
    }

    private func playedToggle(count: Int) -> some View {
        Button {
            Haptics.select()
            showsPlayed.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                Text("\(L10n.played) · \(count)")
                Spacer()
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(showsPlayed ? 180 : 0))
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(.white.opacity(0.1), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.press)
        .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 4, trailing: 15))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// [entries] of the play order from [base] on, which can be reordered
    /// among themselves.
    private func rows(_ entries: [Entry], base: Int, dimmed: Bool) -> some View {
        ForEach(entries, id: \.item.id) { entry in
            row(entry, dimmed: dimmed)
        }
        .onMove { offsets, destination in
            model.player.move(
                fromOffsets: IndexSet(offsets.map { $0 + base }), toOffset: destination + base)
        }
    }

    private func row(_ entry: Entry, dimmed: Bool) -> some View {
        let player = model.player
        let (index, item) = entry
        let isCurrent = index == player.queue.currentIndex
        return QueueRow(
            item: item, isCurrent: isCurrent, editing: editing, selected: selection.contains(item.id)
        ) {
            tap(item, index: index)
        }
        .opacity(dimmed ? 0.55 : 1)
        .id(item.id)
        .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 0, trailing: 12))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .moveDisabled(isCurrent)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isCurrent {
                Button(L10n.playnext, systemImage: "text.line.first.and.arrowtriangle.forward") {
                    Haptics.tap()
                    player.playNext(at: index)
                }
                .tint(.indigo)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isCurrent {
                Button(L10n.delete, systemImage: "trash", role: .destructive) {
                    player.remove(at: [index])
                }
            }
        }
        .contextMenu {
            if !isCurrent {
                Button(L10n.playnext, systemImage: "text.line.first.and.arrowtriangle.forward") {
                    player.playNext(at: index)
                }
                Button(L10n.removefromqueue, systemImage: "minus.circle", role: .destructive) {
                    player.remove(at: [index])
                }
                Divider()
            }
            let favourite = model.favouriteIDs.contains(item.stid)
            Button(favourite ? L10n.unlike : L10n.like, systemImage: favourite ? "heart.fill" : "heart") {
                Task { await model.toggleFavourite(item.track) }
            }
            if model.canStartRadio(item.track) {
                Button(L10n.startradio, systemImage: "dot.radiowaves.left.and.right") { model.startRadio(item.track) }
            }
            Button(L10n.addtoplaylist, systemImage: "music.note.list") {
                Task { await model.addToPlaylist([item.track]) }
            }
            if let album = item.track.album, !album.id.isEmpty {
                Divider()
                Button(L10n.album, systemImage: "square.stack") {
                    Task { await model.showAlbum(album.id) }
                }
            }
            ForEach(item.track.artists, id: \.id) { artist in
                Button(artist.name ?? L10n.artist, systemImage: "music.microphone") {
                    Task { await model.showArtist(artist) }
                }
            }
        }
    }

    private func tap(_ item: QueueItem, index: Int) {
        let player = model.player
        #if os(macOS)
            // Letting go of a dragged song isn't a click on the one under it
            if Date.now.timeIntervalSince(dragGeometry.droppedAt) < 0.3 { return }
        #endif
        if editing {
            if !selection.insert(item.id).inserted { selection.remove(item.id) }
        } else if index == player.queue.currentIndex {
            player.togglePlayback()
        } else {
            player.skip(to: index)
        }
    }

    // MARK: - The bar on top

    /// Shuffle on the left, which the player has no other button for, and
    /// on the right listening together and the menu with everything else;
    /// lyrics and closing the queue are in the player's own controls.
    private var bar: some View {
        let player = model.player
        let session = model.listening
        let others = session.listeners.filter { $0.id != session.userID && $0.isPresent }.count
        return HStack(spacing: 10) {
            if editing {
                Button {
                    editing = false
                    selection = []
                } label: {
                    Label(L10n.done, systemImage: "checkmark")
                        .barPill(isOn: true)
                }
                .buttonStyle(.press)
            } else {
                Button {
                    player.setShuffle(!player.queue.shuffleEnabled)
                } label: {
                    Label(L10n.shuffle, systemImage: "shuffle")
                        .barPill(isOn: player.queue.shuffleEnabled)
                }
                .buttonStyle(.press)
                .disabled(!player.canShuffle)
                .opacity(player.canShuffle ? 1 : 0.55)
                let repeatMode = player.queue.repeatMode
                Button {
                    model.cycleRepeat()
                } label: {
                    Image(systemName: repeatMode == .one ? "repeat.1" : "repeat")
                        .contentTransition(.symbolEffect(.replace))
                        .barPill(isOn: repeatMode != .off)
                }
                .buttonStyle(.press)
                .accessibilityLabel(L10n.repeatmode)
                .sensoryFeedback(.selection, trigger: repeatMode)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button {
                    model.showsListenTogether = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: session.isActive ? "person.2.wave.2.fill" : "person.2.wave.2")
                        if others > 0 {
                            Text("\(others)").font(.system(size: 14, weight: .bold).monospacedDigit())
                        }
                    }
                    .foregroundStyle(session.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .contentShape(.rect)
                }
                .buttonStyle(.press)
                if !model.handoff.devices.isEmpty {
                    Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 20)
                    Menu {
                        TransferMenuItems()
                    } label: {
                        Image(systemName: model.handoff.busyWith == nil ? "laptopcomputer.and.iphone" : "ellipsis")
                            .symbolEffect(.pulse, isActive: model.handoff.busyWith != nil)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 42)
                            .contentShape(.rect)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.tappable)
                    .accessibilityLabel(L10n.transferto)
                }
                Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 20)
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.white)
                        .padding(.horizontal, 15)
                        .frame(height: 42)
                        .contentShape(.rect)
                }
                .menuStyle(.button)
                .buttonStyle(.tappable)
            }
            .font(.system(size: 16, weight: .semibold))
            .playerChrome(in: Capsule())
        }
        .padding(.horizontal, 15)
        .padding(.top, 12)
        .tint(model.nowPlaying.accent)
        .sensoryFeedback(.selection, trigger: player.queue.shuffleEnabled)
        .animation(.snappy, value: editing)
        .animation(.snappy, value: session.isActive)
    }

    @ViewBuilder private var menuItems: some View {
        if editing {
            Button(L10n.cancel, systemImage: "xmark") {
                editing = false
                selection = []
            }
            Button(L10n.clear, systemImage: "trash", role: .destructive) { removeSelected() }
                .disabled(selection.isEmpty)
            Button(L10n.download, systemImage: "icloud.and.arrow.down") { download(selectedOnly: true) }
        } else {
            Button(L10n.edit, systemImage: "pencil") { editing = true }
            Divider()
            Button(L10n.saveasplaylist, systemImage: "music.note.list") {
                Task { await model.addToPlaylist(queueTracks(), creating: true) }
            }
            Button(L10n.download, systemImage: "icloud.and.arrow.down") { download(selectedOnly: false) }
            Divider()
            Button(L10n.clearupcoming, systemImage: "text.badge.xmark", role: .destructive) {
                Haptics.tap()
                model.player.clearUpcoming()
            }
            .disabled(model.player.queue.upcoming.isEmpty)
            Button(L10n.halt, systemImage: "stop.fill") { confirmHalt = true }
        }
    }

    /// The queue's tracks in play order, each once.
    private func queueTracks(_ ids: Set<UUID>? = nil) -> [Track] {
        let queue = model.player.queue
        var seen: Set<String> = []
        return queue.playOrder.map { queue.items[$0] }
            .filter { ids?.contains($0.id) ?? true }
            .map(\.track)
            .filter { seen.insert($0.id).inserted }
    }

    private func removeSelected() {
        let indexes = model.player.queue.items.indices.filter { selection.contains(model.player.queue.items[$0].id) }
        model.player.remove(at: indexes)
        editing = false
        selection = []
    }

    /// Downloads the selected tracks, or all when none are selected, into an
    /// offline playlist.
    private func download(selectedOnly: Bool) {
        let tracks = queueTracks(selectedOnly && !selection.isEmpty ? selection : nil)
        editing = false
        selection = []
        Task { await model.addToPlaylist(tracks, kind: .offline) }
    }
}

/// An entry of the queue and its index in the queue's items.
private typealias QueueEntry = (index: Int, item: QueueItem)

/// The queue's entries in play order, split into its parts.
private struct QueueParts {
    let position: Int
    let played: [QueueEntry]
    let queued: [QueueEntry]
    let collection: [QueueEntry]
    let added: [QueueEntry]

    init(_ queue: PlaybackQueue) {
        let entries: [QueueEntry] = queue.playOrder.map { ($0, queue.items[$0]) }
        position = queue.position ?? 0
        played = Array(entries.prefix(position))
        queued = Array(entries.dropFirst(position + 1).prefix(queue.queuedCount))
        collection = Array(entries.dropFirst(position + 1 + queued.count).prefix(queue.collectionCount))
        added = Array(entries.dropFirst(position + 1 + queued.count + collection.count))
    }

    var upcoming: [QueueEntry] { queued + collection + added }

    subscript(part: QueuePart) -> [QueueEntry] {
        switch part {
        case .queued: queued
        case .collection: collection
        case .added: added
        }
    }

    /// Where [part] starts in the play order.
    func base(of part: QueuePart) -> Int {
        switch part {
        case .queued: position + 1
        case .collection: position + 1 + queued.count
        case .added: position + 1 + queued.count + collection.count
        }
    }
}

#if os(macOS)
    // MARK: - Dragging on a Mac

    /// A song being dragged to another place in the queue.
    private struct QueueDrag: Equatable {
        var item: QueueItem
        /// Where it was picked up, and where it drops if let go now.
        var origin: QueueSlot
        var slot: QueueSlot
        /// How far below the row's top it was grabbed.
        var grab: CGFloat
        /// The pointer's height in the list's visible area.
        var pointer: CGFloat
        /// The slot across a part's header the song is pushed toward, which it
        /// moves to after a moment there or a harder push.
        var crossing: QueueSlot?
    }

    /// A place in a part of the queue, counted without the dragged song.
    private struct QueueSlot: Hashable {
        var part: QueuePart
        var index: Int
    }

    /// Where the rows and headers are in the list's visible area, kept out of
    /// the view's state so scrolling doesn't redraw the queue.
    private final class DragGeometry {
        var rows: [UUID: CGRect] = [:]
        var headers: [QueuePart: CGRect] = [:]
        var gap: CGRect?
        var scroll: ScrollGeometry?
        /// Whether the press dragging now started off any song that moves.
        var refused = false
        var droppedAt = Date.distantPast
    }

    private enum DragRow: Identifiable {
        case entry(QueueEntry)
        /// The empty place the dragged song drops into.
        case gap

        var id: AnyHashable {
            switch self {
            case .entry(let entry): AnyHashable(entry.item.id)
            case .gap: AnyHashable("gap")
            }
        }
    }

    /// Fills over [seconds] while a dragged song waits at a part's header,
    /// showing when it goes across.
    private struct DwellBar: View {
        let seconds: Double
        let color: Color
        @State private var filled = false

        var body: some View {
            Capsule()
                .fill(color)
                .frame(height: 3)
                .scaleEffect(x: filled ? 1 : 0, anchor: .leading)
                .onAppear { withAnimation(.linear(duration: seconds)) { filled = true } }
        }
    }

    extension QueuePanel {
        fileprivate static let viewport = "queue.viewport"
        fileprivate static let rowHeight: CGFloat = 85
        fileprivate static let rowInsets = EdgeInsets(top: 0, leading: 15, bottom: 0, trailing: 12)
        /// How far past a part's header a song has to be pushed to cross it at
        /// once, and how long it otherwise waits there before crossing.
        fileprivate static let push: CGFloat = 56
        fileprivate static let dwellSeconds = 0.6
        /// How close to the list's top or bottom a dragged song scrolls it.
        fileprivate static let scrollEdge: CGFloat = 60

        /// The queue in a stack rather than a list, so a song held and dragged
        /// floats over it and the others make room. Within a part it moves
        /// freely; at a part's header it holds back, and crosses into the next
        /// part only after waiting there or being pushed further.
        fileprivate func dragList(_ parts: QueueParts) -> some View {
            let dragging = drag != nil
            return ScrollView {
                LazyVStack(spacing: 0) {
                    if model.listening.isActive {
                        listeningBanner.padding(EdgeInsets(top: 0, leading: 15, bottom: 6, trailing: 15))
                    }
                    if !parts.played.isEmpty {
                        playedToggle(count: parts.played.count)
                            .padding(EdgeInsets(top: 0, leading: 15, bottom: 4, trailing: 15))
                        if showsPlayed {
                            ForEach(parts.played, id: \.item.id) { entry in
                                row(entry, dimmed: true).padding(Self.rowInsets)
                            }
                        }
                    }
                    ForEach(shownParts(parts, dragging: dragging), id: \.self) { part in
                        let crossed = crossedHeader == part
                        partHeader(part, parts)
                            .scaleEffect(crossed ? 1.04 : 1, anchor: .leading)
                            .padding(EdgeInsets(top: 0, leading: 15, bottom: 4, trailing: 15))
                            .overlay(alignment: .bottom) {
                                if crossed {
                                    DwellBar(seconds: Self.dwellSeconds, color: model.nowPlaying.accent)
                                        .padding(.horizontal, 15)
                                }
                            }
                            .animation(.snappy(duration: 0.2), value: crossed)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.viewport)) } action: {
                                dragGeometry.headers[part] = $0
                            }
                        ForEach(dragRows(part, parts)) { dragRow in
                            switch dragRow {
                            case .entry(let entry):
                                row(entry, dimmed: false)
                                    .padding(Self.rowInsets)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.viewport)) } action: {
                                        dragGeometry.rows[entry.item.id] = $0
                                    }
                                    .onDisappear { dragGeometry.rows[entry.item.id] = nil }
                            case .gap:
                                gap
                            }
                        }
                    }
                }
                .simultaneousGesture(reorder, isEnabled: !editing)
                .animation(.snappy(duration: 0.28), value: drag?.slot)
                .animation(.snappy(duration: 0.28), value: dragging)
            }
            .coordinateSpace(.named(Self.viewport))
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, geometry in
                dragGeometry.scroll = geometry
                // Scrolled under a still pointer, the song is over other rows
                if drag != nil { settle() }
            }
            .overlay(alignment: .top) { floatingRow }
            // A drag the system cancelled still drops the song where it is
            .onChange(of: pressing) { _, pressing in
                if !pressing { drop() }
            }
        }

        /// The rows of [part], with the gap where the dragged song would go.
        private func dragRows(_ part: QueuePart, _ parts: QueueParts) -> [DragRow] {
            guard let drag else { return parts[part].map { .entry($0) } }
            var rows: [DragRow] = parts[part].filter { $0.item.id != drag.item.id }.map { .entry($0) }
            if drag.slot.part == part { rows.insert(.gap, at: min(drag.slot.index, rows.count)) }
            return rows
        }

        /// The header between the dragged song and the part it's pushed toward.
        private var crossedHeader: QueuePart? {
            guard let drag, let crossing = drag.crossing else { return nil }
            let order = QueuePart.allCases
            return order.firstIndex(of: crossing.part)! < order.firstIndex(of: drag.slot.part)!
                ? drag.slot.part : crossing.part
        }

        private var gap: some View {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .background(.white.opacity(0.06), in: .rect(cornerRadius: 16, style: .continuous))
                .frame(height: Self.rowHeight)
                .padding(EdgeInsets(top: 0, leading: 7, bottom: 0, trailing: 4))
                .transition(.opacity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.viewport)) } action: { frame in
                    dragGeometry.gap = frame
                    // Once the rows made room, the song may already be past the next one
                    Task { settle() }
                }
        }

        /// The dragged song, under the pointer.
        @ViewBuilder private var floatingRow: some View {
            if let drag {
                QueueRow(item: drag.item, isCurrent: false, editing: false, selected: false) {}
                    .padding(.horizontal, 8)
                    .background(.white.opacity(0.14), in: .rect(cornerRadius: 16, style: .continuous))
                    .background(.ultraThinMaterial, in: .rect(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                    .scaleEffect(1.03)
                    .padding(EdgeInsets(top: 0, leading: 7, bottom: 0, trailing: 4))
                    .offset(y: floatingTop(drag))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }

        /// Where the dragged song's top is: under the pointer, except that at
        /// the edge of its part it lags behind, as the header holds it back.
        private func floatingTop(_ drag: QueueDrag) -> CGFloat {
            var center = drag.pointer - drag.grab + Self.rowHeight / 2
            if let gap = dragGeometry.gap, isAtEdge(drag, toward: center - gap.midY) {
                center = gap.midY + (center - gap.midY) * 0.4
            }
            return center - Self.rowHeight / 2
        }

        /// Whether the dragged song's gap is at the edge of its part that
        /// [offset] points to, with another part beyond it.
        private func isAtEdge(_ drag: QueueDrag, toward offset: CGFloat) -> Bool {
            let parts = QueueParts(model.player.queue)
            let shown = shownParts(parts, dragging: true)
            guard let at = shown.firstIndex(of: drag.slot.part) else { return false }
            if offset < 0 { return drag.slot.index == 0 && at > 0 }
            let count = parts[drag.slot.part].filter { $0.item.id != drag.item.id }.count
            return drag.slot.index >= count && at < shown.count - 1
        }

        private var reorder: some Gesture {
            DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.viewport))
                .updating($pressing) { _, pressing, _ in pressing = true }
                .onChanged { value in
                    if drag == nil {
                        guard !dragGeometry.refused, pickUp(at: value.startLocation) else {
                            dragGeometry.refused = true
                            return
                        }
                    }
                    drag?.pointer = value.location.y
                    settle()
                    scrollIfAtEdge()
                }
                .onEnded { _ in drop() }
        }

        /// Picks up the song still to play under [point], if any.
        private func pickUp(at point: CGPoint) -> Bool {
            let parts = QueueParts(model.player.queue)
            for part in QueuePart.allCases {
                for (offset, entry) in parts[part].enumerated() {
                    guard let frame = dragGeometry.rows[entry.item.id], frame.contains(point) else { continue }
                    let slot = QueueSlot(part: part, index: offset)
                    dragGeometry.gap = frame
                    drag = QueueDrag(item: entry.item, origin: slot, slot: slot, grab: point.y - frame.minY, pointer: point.y)
                    return true
                }
            }
            return false
        }

        /// Moves the gap toward the dragged song: past the rows it's dragged
        /// over, and past a part's header only once the song has waited there
        /// or is pushed further. One row at a time, since the rows' places
        /// are known again only once they made room.
        private func settle() {
            guard var drag else { return }
            let parts = QueueParts(model.player.queue)
            let shown = shownParts(parts, dragging: true)
            // It began playing meanwhile, or was removed
            guard parts.upcoming.contains(where: { $0.item.id == drag.item.id }),
                let at = shown.firstIndex(of: drag.slot.part)
            else {
                cancelDrag()
                return
            }
            let entries = parts[drag.slot.part].filter { $0.item.id != drag.item.id }
            drag.slot.index = min(drag.slot.index, entries.count)
            let center = drag.pointer - drag.grab + Self.rowHeight / 2
            var crossing: QueueSlot?
            var pushedThrough = false
            if drag.slot.index > 0, let above = dragGeometry.rows[entries[drag.slot.index - 1].item.id],
                center < above.midY
            {
                drag.slot.index -= 1
            } else if drag.slot.index < entries.count, let below = dragGeometry.rows[entries[drag.slot.index].item.id],
                center > below.midY
            {
                drag.slot.index += 1
            } else if drag.slot.index == 0, at > 0, let header = dragGeometry.headers[drag.slot.part],
                center < header.minY
            {
                let part = shown[at - 1]
                crossing = QueueSlot(part: part, index: parts[part].filter { $0.item.id != drag.item.id }.count)
                pushedThrough = center < header.minY - Self.push
            } else if drag.slot.index == entries.count, at < shown.count - 1,
                let header = dragGeometry.headers[shown[at + 1]], center > header.maxY
            {
                crossing = QueueSlot(part: shown[at + 1], index: 0)
                pushedThrough = center > header.maxY + Self.push
            }
            if let crossing, pushedThrough {
                dwell?.cancel()
                drag.slot = crossing
                drag.crossing = nil
                Haptics.edge()
            } else if crossing != drag.crossing {
                // Waiting at the header, it crosses after a moment
                drag.crossing = crossing
                dwell?.cancel()
                if let crossing {
                    dwell = Task {
                        try? await Task.sleep(for: .seconds(Self.dwellSeconds))
                        guard !Task.isCancelled, self.drag?.crossing == crossing else { return }
                        self.drag?.slot = crossing
                        self.drag?.crossing = nil
                        Haptics.edge()
                    }
                }
            }
            if self.drag != drag { self.drag = drag }
        }

        /// How fast to scroll for the dragged song near the list's top or
        /// bottom, in points a frame; negative is up.
        private func scrollSpeed() -> CGFloat {
            guard let drag, let geometry = dragGeometry.scroll else { return 0 }
            let height = geometry.containerSize.height
            if drag.pointer < Self.scrollEdge { return -(Self.scrollEdge - drag.pointer) * 0.3 }
            if drag.pointer > height - Self.scrollEdge { return (drag.pointer - (height - Self.scrollEdge)) * 0.3 }
            return 0
        }

        /// Scrolls the list while the dragged song is near its top or bottom.
        private func scrollIfAtEdge() {
            guard autoscroll == nil, scrollSpeed() != 0 else { return }
            autoscroll = Task {
                while !Task.isCancelled, drag != nil, let geometry = dragGeometry.scroll {
                    let speed = scrollSpeed()
                    if speed == 0 { break }
                    let top = -geometry.contentInsets.top
                    let bottom = max(
                        top, geometry.contentSize.height - geometry.containerSize.height + geometry.contentInsets.bottom)
                    let y = min(max(geometry.contentOffset.y + speed, top), bottom)
                    if y != geometry.contentOffset.y { scroll.scrollTo(y: y) }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                autoscroll = nil
            }
        }

        private func cancelDrag() {
            dwell?.cancel()
            autoscroll?.cancel()
            drag = nil
        }

        /// Moves the dragged song into the part and place of its gap.
        private func drop() {
            dragGeometry.refused = false
            guard let drag else { return }
            cancelDrag()
            dragGeometry.droppedAt = .now
            let player = model.player
            let queue = player.queue
            guard drag.slot != drag.origin, let position = queue.position,
                let source = queue.playOrder.firstIndex(where: { queue.items[$0].id == drag.item.id }),
                source > position
            else { return }
            // Where the song goes in the play order without it
            let parts = QueueParts(queue)
            var target = position + 1
            for part in QueuePart.allCases {
                let count = parts[part].filter { $0.item.id != drag.item.id }.count
                if part == drag.slot.part {
                    target += min(drag.slot.index, count)
                    break
                }
                target += count
            }
            withAnimation(.snappy(duration: 0.28)) {
                player.move(fromOffsets: [source], toOffset: source < target ? target + 1 : target, into: drag.slot.part)
            }
        }
    }
#endif

/// An entry of the queue: a big cover, title and artists, and the playing dot
/// with a handle, or a checkmark while editing.
private struct QueueRow: View {
    @Environment(AppModel.self) private var model
    let item: QueueItem
    let isCurrent: Bool
    let editing: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12.5) {
                CoverImage(url: item.track.coverURL(size: 150))
                    .frame(width: 65, height: 65)
                    .coverShape(7.5)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.track.name)
                        .font(.system(size: 18.5, weight: .semibold))
                    Text(item.track.artistNames)
                        .font(.system(size: 14))
                        .opacity(0.78)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.player.suggestedIDs.contains(item.id), !editing {
                    // A suggestion of smart shuffle, which a tap keeps in the playlist
                    Button {
                        Task { await model.keepSuggestion(item) }
                    } label: {
                        Label(L10n.addtoplaylist, systemImage: "plus.circle")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 22))
                            .frame(width: 40, height: 40)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "sparkles").font(.system(size: 10)).offset(x: 2, y: 4)
                    }
                } else if item.isMix {
                    Image(systemName: "sparkles").font(.caption).opacity(0.6)
                }
                if let adder = model.listening.listener(item.addedBy), !editing {
                    // Who added it, while listening together
                    ListenerAvatar(listener: adder, size: 22)
                        .help("\(L10n.addedby) \(adder.name)")
                        .accessibilityLabel("\(L10n.addedby) \(adder.name)")
                }
                if editing {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 25))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 47, height: 47)
                } else {
                    // Holding a row lifts it to reorder, so it needs no handle
                    TrackStatus(stid: item.stid, isCurrent: isCurrent)
                }
            }
            .foregroundStyle(.white)
            .frame(height: 85)
            .padding(.horizontal, isCurrent ? 8 : 0)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.12))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.tappable)
    }
}

/// How many tracks are still to come, how long they take and when they end,
/// kept apart so only it follows the playback position.
private struct QueueSummary: View {
    @Environment(AppModel.self) private var model
    let upcoming: [(index: Int, item: QueueItem)]

    var body: some View {
        let player = model.player
        let left = max(player.duration - player.progress.position, 0) + upcoming.reduce(0) { $0 + $1.item.duration }
        // To the minute, so it doesn't change with every tick
        let minutes = (left / 60).rounded(.up)
        let locale = Locale(identifier: L10n.selectedLanguage)
        let length = Duration.seconds(minutes * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
        let end = Date.now.addingTimeInterval(minutes * 60).formatted(
            Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        VStack(alignment: .leading, spacing: 3) {
            Text("\(upcoming.count) \(L10n.plustracks) · \(length) · \(L10n.endsat) \(end)")
            if player.isMixing {
                Label(L10n.mixkeepsgoing, systemImage: "sparkles")
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white.opacity(0.65))
    }
}

extension View {
    /// A label as a frosted pill in the queue's bar, lit when [isOn].
    fileprivate func barPill(isOn: Bool) -> some View {
        font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isOn ? .black.opacity(0.8) : .white)
            .padding(.horizontal, 16)
            .frame(height: 42)
            .contentShape(.capsule)
            .playerChrome(in: Capsule(), isOn: isOn)
            .animation(.snappy, value: isOn)
    }
}

extension AppModel {
    /// Off, then the track, then the whole queue, as in the Flutter app;
    /// a running sleep alarm keeps it as it is.
    func cycleRepeat() {
        guard player.activeSleepAlarm == -1 else {
            messages.show(L10n.sleepalarmisenabled, systemImage: "alarm", isError: true)
            return
        }
        let next: RepeatMode =
            switch player.queue.repeatMode {
            case .off: .one
            case .one: .all
            case .all: .off
            }
        player.setRepeatMode(next)
    }
}
