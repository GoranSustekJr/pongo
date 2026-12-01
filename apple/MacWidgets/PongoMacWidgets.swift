import SwiftUI
import WidgetKit

/// The Mac's widgets for the desktop and Notification Center, and its
/// controls for Control Center and the menu bar.
@main
struct PongoMacWidgets: WidgetBundle {
    var body: some Widget {
        MacNowPlayingWidget()
        MacTopSongsWidget()
        MacOverviewWidget()
        PlayPauseControl()
        NextSongControl()
        PreviousSongControl()
    }
}
