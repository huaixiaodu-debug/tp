import SwiftUI

@main
struct NinebotDashXApp: App {
    @StateObject private var controller = DashboardController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(controller)
                .onAppear { controller.start() }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .background && !controller.streaming {
                        // non-streaming background: sensors sleep to save power
                        controller.logStore.log("未开启投屏，退入后台已暂停 GPS 与惯导采集")
                    } else if newPhase == .active {
                        controller.renderPreviewNow()
                    }
                }
        }
    }
}
