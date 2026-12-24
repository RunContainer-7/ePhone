//
//  ePhoneApp.swift
//  ePhone
//
//  App entry point: a native bottom tab bar with the phone library and
//  Settings.
//

import SwiftUI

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
    }
}
