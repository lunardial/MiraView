import SwiftUI
import AVFoundation

@main
struct MiraViewApp: App {
    init() {
        // マナーモードでも音が出るように、動画再生用のオーディオセッションにする
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
        }
    }
}
