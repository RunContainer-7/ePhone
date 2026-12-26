//
//  ePhoneApp.swift
//  ePhone
//
//  App entry point: a native bottom tab bar with the phone library and
//  Settings.
//

import SwiftUI
import UIKit

@main
struct EPhoneApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            RootTabView(store: store)
                .preferredColorScheme(.dark)
                .onAppear {
                    store.reload()
                }
        }
    }
}

struct RootTabView: View {
    @ObservedObject var store: LibraryStore
    @StateObject private var updateChecker = UpdateChecker()

    var body: some View {
        TabView {
            HomeLibraryView(store: store)
                .tabItem {
                    Label("Library", systemImage: "iphone")
                }
            SettingsView(store: store)
                .tabItem {
                    Label("Settings", systemImage: "gear")
                }
        }
        .onAppear {
            updateChecker.checkForUpdates()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            updateChecker.checkForUpdates()
        }
        // The single new-build notice: a popup with Download and Later.
        .alert(item: $updateChecker.notice) { notice in
            Alert(title: Text("New build available"),
                  message: Text(notice.message),
                  primaryButton: .default(Text("Download")) {
                      UIApplication.shared.open(notice.downloadURL)
                      updateChecker.notice = nil
                  },
                  secondaryButton: .cancel(Text("Later")) {
                      updateChecker.notice = nil
                  })
        }
    }
}
