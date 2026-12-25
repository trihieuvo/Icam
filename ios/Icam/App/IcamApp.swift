import SwiftUI

@main
struct IcamApp: App {
    @StateObject private var viewModel = IcamViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
        }
    }
}
