// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Carbon.HIToolbox
import Foundation
import RadioEngine

/// A global keyboard shortcut in Carbon terms (`kVK_*` key code, `cmdKey`-style modifier mask).
struct Shortcut: Codable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// ⌃⌥⌘F.
    static let defaultBypass = Shortcut(keyCode: UInt32(kVK_ANSI_F),
                                        modifiers: UInt32(controlKey | optionKey | cmdKey))

    /// Whether this can be the global bypass shortcut: at least two of ⌃, ⌥ and ⌘ (⇧ may be
    /// added but never counts). Fewer belong to other apps or to typing. The recorder and the
    /// model both use this rule.
    var isAllowed: Bool {
        [controlKey, optionKey, cmdKey].filter { modifiers & UInt32($0) != 0 }.count >= 2
    }

    /// The ⌃⌥⇧⌘ bits only; Fn, numeric-pad and other flags are not part of a shortcut.
    static let modifierMask = UInt32(controlKey | optionKey | shiftKey | cmdKey)
}

/// Everything the app remembers between launches.
///
/// Decoding is per field: a missing or unreadable field takes its default and the others are
/// kept, so settings saved by an older build survive fields added later. After decoding the
/// profiles are repaired: the four built-ins come first (stored edits kept), then the custom
/// ones, and the selection always names one of them.
struct AppSettings: Codable, Equatable {
    static let volumeRange: ClosedRange<Float> = -60...12
    static let defaultInput = DeviceRef(uid: "", name: "USB PnP Sound Device",
                                        manufacturer: "C-Media Electronics Inc.")

    var profiles: [Profile] = Profile.builtIn
    var selectedProfileName: String = Profile.builtIn[0].name
    /// Output volume in dB, kept within `volumeRange`.
    var volumeDb: Float = 0 {
        didSet { volumeDb = Self.clampVolume(volumeDb) }
    }
    var input: DeviceRef? = AppSettings.defaultInput
    var output: OutputChoice = .systemDefault
    var nrModel: NRModel = .defaultModel
    var openAtLogin = false
    var startOnLaunch = false
    var bypassShortcut: Shortcut = .defaultBypass
    /// The first-run explanation has been accepted ("Continue"). "Not now" leaves it false.
    var firstRunDone = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case profiles, selectedProfileName, volumeDb, input, output, nrModel
        case openAtLogin, startOnLaunch, bypassShortcut, firstRunDone
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        // Element by element: a malformed profile is dropped and the others are kept.
        let lossy = (try? c.decodeIfPresent([Lossy<Profile>].self, forKey: .profiles)) ?? nil
        profiles = lossy?.compactMap(\.value) ?? Profile.builtIn
        selectedProfileName = field(.selectedProfileName, Profile.builtIn[0].name)
        volumeDb = Self.clampVolume(field(.volumeDb, Float(0)))
        // A stored null means "no input chosen"; only a missing key takes the default.
        if c.contains(.input), (try? c.decodeNil(forKey: .input)) == true {
            input = nil
        } else {
            input = field(.input, AppSettings.defaultInput)
        }
        output = field(.output, OutputChoice.systemDefault)
        nrModel = field(.nrModel, NRModel.defaultModel)
        openAtLogin = field(.openAtLogin, false)
        startOnLaunch = field(.startOnLaunch, false)
        bypassShortcut = field(.bypassShortcut, Shortcut.defaultBypass)
        firstRunDone = field(.firstRunDone, false)
        repairProfiles()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(selectedProfileName, forKey: .selectedProfileName)
        try c.encode(volumeDb, forKey: .volumeDb)
        try c.encode(input, forKey: .input)          // null when no input is chosen
        try c.encode(output, forKey: .output)
        try c.encode(nrModel, forKey: .nrModel)
        try c.encode(openAtLogin, forKey: .openAtLogin)
        try c.encode(startOnLaunch, forKey: .startOnLaunch)
        try c.encode(bypassShortcut, forKey: .bypassShortcut)
        try c.encode(firstRunDone, forKey: .firstRunDone)
    }

    static func isBuiltIn(_ name: String) -> Bool {
        Profile.builtIn.contains { $0.name == name }
    }

    /// Built-ins first and all present, custom profiles after them with unique names, and a
    /// selection that exists.
    mutating func repairProfiles() {
        let builtIns = Profile.builtIn.map { b in profiles.first { $0.name == b.name } ?? b }
        var seen = Set(builtIns.map(\.name))
        let customs = profiles.filter { seen.insert($0.name).inserted }
        profiles = builtIns + customs
        if !profiles.contains(where: { $0.name == selectedProfileName }) {
            selectedProfileName = profiles[0].name
        }
    }

    private static func clampVolume(_ v: Float) -> Float {
        v.isNaN ? 0 : min(max(v, volumeRange.lowerBound), volumeRange.upperBound)
    }
}

/// Decodes a `T`, or nil when the value is malformed, without failing the enclosing array.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// Keeps `AppSettings` as one JSON blob under `"settings.v1"`.
struct SettingsStore {
    static let key = "settings.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// The stored settings, or the defaults when there are none or they cannot be read.
    func load() -> AppSettings {
        guard let data = defaults.data(forKey: Self.key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return settings
    }

    func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
