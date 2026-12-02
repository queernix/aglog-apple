import SwiftUI

/// M1 shell: sidebar with the FR-1 destination structure as placeholders; the detail
/// area hosts the connection view until the M2–M4 views land.
struct ContentView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var model = appModel
        NavigationSplitView {
            SidebarView()
        } detail: {
            ConnectionView()
        }
        .task { await model.run() }
    }
}

#Preview {
    let model = AppModel(config: AppConfig())
    return NavigationSplitView {
        SidebarView()
    } detail: {
        ConnectionView()
    }
    .environment(model)
}
