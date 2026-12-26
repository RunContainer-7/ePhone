//
//  AppPreferences.swift
//  ePhone
//
//  User preferences shared by Settings and the emulator screens.
//

import Foundation

enum AppPreferences {
    /// UserDefaults key for the Settings toggle that hides the phone frame
    /// and shows only the screen while a phone runs.
    static let fullScreenEmulationKey = "ephone.fullScreenEmulation"
    /// UserDefaults key for the Settings toggle that plays sound from QEMU
    /// phones on the iPhone speakers. On by default.
    static let soundEnabledKey = "ephone.guestSound"
}
