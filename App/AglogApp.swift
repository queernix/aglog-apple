import SwiftUI

@main
struct AglogApp: App {
    @State private var appModel: AppModel

    init() {
        let config = AppConfig()
        let model = AppModel(config: config)
        _appModel = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup("Aglog") {
            ContentView()
                .environment(appModel)
        }
        Settings {
            SettingsView()
                .environment(appModel)
        }
    }
}
