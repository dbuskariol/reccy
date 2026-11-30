import AVFoundation
import AVKit
import SwiftUI

/// Native Metal-backed AVPlayerView surface without built-in hover transport,
/// shared by Library and Editor so custom scrubbers and overlays never compete
/// with a second system control bar.
struct NativeVideoPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.player = player
        playerView.controlsStyle = .none
        playerView.videoGravity = .resizeAspect
        playerView.showsFrameSteppingButtons = false
        playerView.showsFullScreenToggleButton = false
        playerView.updatesNowPlayingInfoCenter = false
        playerView.allowsVideoFrameAnalysis = false
        playerView.preferredDisplayDynamicRange = .automatic
        return playerView
    }

    func updateNSView(_ playerView: AVPlayerView, context: Context) {
        if playerView.player !== player {
            playerView.player = player
        }
    }

    static func dismantleNSView(_ playerView: AVPlayerView, coordinator: Void) {
        playerView.player = nil
    }
}
