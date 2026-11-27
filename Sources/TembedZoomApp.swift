import SwiftUI

@main
struct TembedZoomApp: App {
    var body: some Scene {
        WindowGroup {
            Zoom50xView()
                .preferredColorScheme(.dark)
        }
    }
}
