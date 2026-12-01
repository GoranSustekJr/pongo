import AppIntents
import SwiftUI
import WidgetKit

// The Mac's own widgets. On the desktop they turn plain and see-through while
// windows are in front of them (the vibrant rendering mode), so their colors
// only apply in full color.

private let teal = Color(red: 0.36, green: 0.85, blue: 0.8)

/// Whether the widget draws in its own colors, rather than the desktop's
/// plain see-through style.
private struct Ink {
    let isFullColor: Bool
    let accent: Color

    init(_ mode: WidgetRenderingMode, accent: Color) {
        isFullColor = mode == .fullColor
        self.accent = isFullColor ? accent : .primary
    }

    var primary: Color { isFullColor ? .white : .primary }
    var secondary: Color { isFullColor ? .white.opacity(0.72) : .secondary }
}

// MARK: - Now playing

/// The song playing, with previous, play or pause and next; the large size
/// also shows what's up next.
struct MacNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: PongoWidgetKind.nowPlaying, provider: SnapshotProvider()) { entry in
            MacNowPlayingView(snapshot: entry.snapshot)
                .widgetURL(PongoLinks.player)
        }
        .configurationDisplayName("Now Playing")
        .description("The song playing in Pongo, with what's up next.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct MacNowPlayingView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    let snapshot: WidgetSnapshot

    var body: some View {
        let ink = Ink(mode, accent: rgbColor(snapshot.accent, fallback: .white))
        Group {
            if let song = snapshot.nowPlaying {
                switch family {
                case .systemSmall: small(song, ink)
                case .systemMedium: medium(song, ink)
                default: large(song, ink)
                }
            } else {
                NothingPlaying(snapshot: snapshot, ink: ink)
            }
        }
        .foregroundStyle(ink.primary)
        .containerBackground(for: .widget) { CoverGradient(snapshot: snapshot) }
    }

    private func small(_ song: WidgetSnapshot.Song, _ ink: Ink) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                WidgetCover(data: song.cover, side: 70, radius: 12)
                Spacer(minLength: 4)
                PlayPauseButton(isPlaying: snapshot.isPlaying, ink: ink, size: 15, circle: 34)
            }
            Spacer(minLength: 6)
            SongTitle(song: song, ink: ink, titleSize: 14, lines: 2)
        }
    }

    private func medium(_ song: WidgetSnapshot.Song, _ ink: Ink) -> some View {
        HStack(spacing: 14) {
            WidgetCover(data: song.cover, side: 124, radius: 14)
            VStack(alignment: .leading, spacing: 0) {
                SongTitle(song: song, ink: ink, titleSize: 16, lines: 2)
                Spacer(minLength: 6)
                TransportControls(isPlaying: snapshot.isPlaying, ink: ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func large(_ song: WidgetSnapshot.Song, _ ink: Ink) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                WidgetCover(data: song.cover, side: 140, radius: 16)
                VStack(alignment: .leading, spacing: 0) {
                    SongTitle(song: song, ink: ink, titleSize: 18, lines: 3)
                    Spacer(minLength: 6)
                    TransportControls(isPlaying: snapshot.isPlaying, ink: ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            UpNextList(snapshot: snapshot, ink: ink)
        }
    }
}

private struct UpNextList: View {
    let snapshot: WidgetSnapshot
    let ink: Ink

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot.label("upNext", "Up next"))
                .font(.system(size: 12, weight: .bold))
                .textCase(.uppercase)
                .foregroundStyle(ink.secondary)
            ForEach(Array((snapshot.upNext ?? []).prefix(3).enumerated()), id: \.offset) { _, song in
                HStack(spacing: 10) {
                    WidgetCover(data: song.cover, side: 34, radius: 6)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(song.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(song.artist).font(.system(size: 11)).foregroundStyle(ink.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Top songs

/// This month's most played songs: three side by side, or five in a list
/// with the month's plays and minutes.
struct MacTopSongsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: PongoWidgetKind.topSongs, provider: SnapshotProvider()) { entry in
            MacTopSongsView(snapshot: entry.snapshot)
                .widgetURL(PongoLinks.topSongs)
        }
        .configurationDisplayName("Top Songs")
        .description("Your most played songs this month.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct MacTopSongsView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    let snapshot: WidgetSnapshot

    var body: some View {
        let ink = Ink(mode, accent: teal)
        VStack(alignment: .leading, spacing: 10) {
            TopSongsHeader(snapshot: snapshot, ink: ink)
            if snapshot.top.isEmpty {
                EmptyTop(ink: ink)
            } else if family == .systemMedium {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(snapshot.top.prefix(3).enumerated()), id: \.offset) { index, song in
                        VStack(alignment: .leading, spacing: 4) {
                            WidgetCover(data: song.cover, side: 62, radius: 10)
                                .overlay(alignment: .topLeading) { RankBadge(rank: index + 1, ink: ink) }
                            Text(song.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(song.artist).font(.system(size: 11)).foregroundStyle(ink.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                TopSongsList(snapshot: snapshot, ink: ink, coverSide: 40)
            }
        }
        .foregroundStyle(ink.primary)
        .containerBackground(for: .widget) { TealGradient() }
    }
}

private struct TopSongsHeader: View {
    let snapshot: WidgetSnapshot
    let ink: Ink

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(snapshot.label("topSongs", "Top songs"), systemImage: "flame.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(ink.accent)
                .widgetAccentable()
            Spacer()
            Text(snapshot.month).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink.secondary)
        }
    }
}

private struct TopSongsList: View {
    let snapshot: WidgetSnapshot
    let ink: Ink
    let coverSide: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(snapshot.top.prefix(5).enumerated()), id: \.offset) { index, song in
                HStack(spacing: 10) {
                    Text("\(index + 1)")
                        .font(.system(size: 15, weight: .heavy).monospacedDigit())
                        .foregroundStyle(index == 0 ? ink.accent : ink.secondary)
                        .frame(width: 18)
                    WidgetCover(data: song.cover, side: coverSide, radius: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(song.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(song.artist).font(.system(size: 11)).foregroundStyle(ink.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let plays = song.plays {
                        Text("\(plays)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(ink.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text("\(snapshot.monthPlays) \(snapshot.label("plays", "plays"))")
                Spacer()
                Text("\(snapshot.monthMinutes) \(snapshot.label("minutes", "minutes").lowercased())")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ink.secondary)
        }
    }
}

private struct RankBadge: View {
    let rank: Int
    let ink: Ink

    var body: some View {
        Text("\(rank)")
            .font(.system(size: 11, weight: .heavy).monospacedDigit())
            .foregroundStyle(ink.isFullColor ? .black : .primary)
            .frame(width: 20, height: 20)
            .background(ink.isFullColor ? AnyShapeStyle(teal) : AnyShapeStyle(.thinMaterial), in: .circle)
            .offset(x: -4, y: -4)
    }
}

private struct EmptyTop: View {
    let ink: Ink

    var body: some View {
        Image(systemName: "chart.bar")
            .font(.title)
            .foregroundStyle(ink.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Overview

/// The extra large widget: the song playing on one side, this month's top
/// songs on the other.
struct MacOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: PongoWidgetKind.overview, provider: SnapshotProvider()) { entry in
            MacOverviewView(snapshot: entry.snapshot)
                .widgetURL(PongoLinks.player)
        }
        .configurationDisplayName("Pongo")
        .description("The song playing and your top songs this month.")
        .supportedFamilies([.systemExtraLarge])
    }
}

private struct MacOverviewView: View {
    @Environment(\.widgetRenderingMode) private var mode
    let snapshot: WidgetSnapshot

    var body: some View {
        let ink = Ink(mode, accent: rgbColor(snapshot.accent, fallback: .white))
        let topInk = Ink(mode, accent: teal)
        HStack(spacing: 22) {
            Group {
                if let song = snapshot.nowPlaying {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .bottom, spacing: 16) {
                            WidgetCover(data: song.cover, side: 170, radius: 18)
                            VStack(alignment: .leading, spacing: 0) {
                                SongTitle(song: song, ink: ink, titleSize: 19, lines: 3)
                                Spacer(minLength: 8)
                                TransportControls(isPlaying: snapshot.isPlaying, ink: ink)
                            }
                        }
                        UpNextList(snapshot: snapshot, ink: ink)
                    }
                } else {
                    NothingPlaying(snapshot: snapshot, ink: ink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(PongoLinks.player)

            Link(destination: PongoLinks.topSongs) {
                VStack(alignment: .leading, spacing: 10) {
                    TopSongsHeader(snapshot: snapshot, ink: topInk)
                    if snapshot.top.isEmpty {
                        EmptyTop(ink: topInk)
                    } else {
                        TopSongsList(snapshot: snapshot, ink: topInk, coverSide: 36)
                    }
                }
                .padding(14)
                .background(
                    ink.isFullColor ? AnyShapeStyle(.black.opacity(0.22)) : AnyShapeStyle(.clear),
                    in: .rect(cornerRadius: 18, style: .continuous))
            }
            .frame(width: 300)
        }
        .foregroundStyle(ink.primary)
        .containerBackground(for: .widget) { CoverGradient(snapshot: snapshot) }
    }
}

// MARK: - Controls for Control Center and the menu bar

struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "PongoPlayPauseControl") {
            ControlWidgetButton(action: TogglePlaybackIntent()) {
                Label("Play or Pause", systemImage: "playpause.fill")
            }
        }
        .displayName("Play or Pause")
        .description("Plays or pauses Pongo.")
    }
}

struct NextSongControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "PongoNextControl") {
            ControlWidgetButton(action: SkipToNextIntent()) {
                Label("Next Song", systemImage: "forward.fill")
            }
        }
        .displayName("Next Song")
        .description("Skips to the next song in Pongo.")
    }
}

struct PreviousSongControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "PongoPreviousControl") {
            ControlWidgetButton(action: SkipToPreviousIntent()) {
                Label("Previous Song", systemImage: "backward.fill")
            }
        }
        .displayName("Previous Song")
        .description("Goes back a song in Pongo.")
    }
}

// MARK: - Pieces

private struct SongTitle: View {
    let song: WidgetSnapshot.Song
    let ink: Ink
    let titleSize: CGFloat
    let lines: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.title).font(.system(size: titleSize, weight: .bold)).lineLimit(lines)
            Text(song.artist).font(.system(size: titleSize - 3)).foregroundStyle(ink.secondary).lineLimit(1)
        }
    }
}

private struct PlayPauseButton: View {
    let isPlaying: Bool
    let ink: Ink
    let size: CGFloat
    let circle: CGFloat

    var body: some View {
        Button(intent: TogglePlaybackIntent()) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(ink.isFullColor ? Color.black : Color.primary)
                .frame(width: circle, height: circle)
                .background(ink.isFullColor ? AnyShapeStyle(ink.accent) : AnyShapeStyle(.thinMaterial), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .widgetAccentable()
    }
}

/// Previous, play or pause, and next.
private struct TransportControls: View {
    let isPlaying: Bool
    let ink: Ink

    var body: some View {
        HStack(spacing: 18) {
            Button(intent: SkipToPreviousIntent()) {
                Image(systemName: "backward.fill").frame(width: 28, height: 28).contentShape(.rect)
            }
            PlayPauseButton(isPlaying: isPlaying, ink: ink, size: 16, circle: 38)
            Button(intent: SkipToNextIntent()) {
                Image(systemName: "forward.fill").frame(width: 28, height: 28).contentShape(.rect)
            }
        }
        .font(.system(size: 17))
        .foregroundStyle(ink.primary)
        .buttonStyle(.plain)
    }
}

private struct NothingPlaying: View {
    let snapshot: WidgetSnapshot
    let ink: Ink

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "music.note").font(.title2).foregroundStyle(ink.secondary)
            Text(snapshot.label("nothingPlaying", "Nothing is playing"))
                .font(.system(size: 15, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// The deep color of the song's cover, darkening to the corner.
private struct CoverGradient: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        LinearGradient(
            colors: [rgbColor(snapshot.background), rgbColor(snapshot.background).mix(with: .black, by: 0.45)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct TealGradient: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.05, green: 0.2, blue: 0.22), Color(red: 0.02, green: 0.07, blue: 0.09)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
