import SwiftUI

@main
struct SmartParkingApp: App {
    @StateObject private var vm = ParkingViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(vm)
        }
    }
}
