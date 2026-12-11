import SwiftUI
import EditaiCore

struct BackgroundTask: Identifiable {
    let id = UUID()
    var title: String
    var progress: Double = 0
}


