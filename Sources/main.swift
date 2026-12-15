import AppKit
import SwiftUI
import UserNotifications

// `--steam <op>` runs one Steam operation in this short-lived process and exits.
if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "--steam" {
  exit(Helper.run(Array(CommandLine.arguments.dropFirst(2))))
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  var store: Store?

  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
  }

  // Keep running in the menu bar after the window closes, so page checks continue.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions { [.banner, .sound] }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    let wid = info["workshopID"] as? String
    let tab = (info["tab"] as? String).flatMap(ModTab.init)
    await MainActor.run {
      if let wid { self.store?.select(workshopID: wid) }
      // Comment notifications open the mod's Engagement tab.
      if let tab { self.store?.tab = tab }
      NSApp.activate(ignoringOtherApps: true)
    }
  }
}

struct ZomboidWorkshopManagerApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
  @StateObject private var store = Store()

  var body: some Scene {
    Window("Zomboid Workshop Manager", id: "main") {
      ContentView()
        .environmentObject(store)
        .environmentObject(store.comments)
        .frame(minWidth: 1180, minHeight: 700)
        .onAppear { delegate.store = store }
    }
    .handlesExternalEvents(matching: ["*"])
    Window("GIF Timeline", id: "gif-timeline") {
      TimelineWindow(maker: store.gifMaker)
    }
    .defaultSize(width: 1000, height: 320)
    Settings { SettingsView().environmentObject(store) }
    MenuBarExtra {
      MenuBarContent().environmentObject(store).environmentObject(store.comments)
    } label: {
      Image(systemName: store.items.contains { $0.needsAttention } ? "shippingbox.and.arrow.backward.fill" : "shippingbox")
    }
  }
}

ZomboidWorkshopManagerApp.main()
