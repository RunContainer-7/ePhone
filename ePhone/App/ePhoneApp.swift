//
//  ePhoneApp.swift
//  ePhone
//
//  App entry point.
//

import SwiftUI

@main
struct EPhoneApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            HomeLibraryView(store: store)
                .preferredColorScheme(.dark)
                .onAppear {
                    store.reload()
                }
        }
    }
}
