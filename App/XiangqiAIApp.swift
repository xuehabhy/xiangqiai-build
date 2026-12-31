import SwiftUI

@main
struct XiangqiAIApp: App {
    @StateObject private var model = AppViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.engine)
                .environmentObject(model.pip)
        }
    }
}
