import Testing
import AppKit
import SwiftUI
@testable import EdmundCore
@testable import edmd

/// Font presets are a saved typographic setup, chosen in Settings ▸ Appearance.
/// They are deliberately *not* a theme kind an editor theme names — that
/// relation is what let a light↔dark switch change the reader's typeface — so
/// what these cover is the round trip: settings → preset → settings.
@Suite("Font presets", .serialized)
@MainActor
struct FontPresetTests {
    init() { ThemeScratch.activate() }


    /// `UserDefaults.standard` and `ThemeStore.shared` are process-global, so
    /// each test puts back what it found.
    private func withCleanSlate(_ body: () throws -> Void) rethrows {
        let d = UserDefaults.standard
        let keys = [AppSettings.Key.themeFont,
                    "EditorFontName", "EditorFontSize",
                    "EditorMonospaceFontName", "EditorMonospaceFontSize",
                    "EditorLineSpacing", "EditorFontCascade", "EditorFontCascadeSizeRatios"]
        let saved = keys.map { ($0, d.object(forKey: $0)) }
        defer {
            for (key, value) in saved {
                if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
            }
            ThemeStore.shared.reload()
        }
        for key in keys { d.removeObject(forKey: key) }
        try body()
    }

    @Test("The shipped preset holds exactly what the app ships with")
    func iowanMatchesTheShippedDefault() throws {
        let iowan = try #require(ThemeStore.shared.fontThemes().first { $0.name == "iowan" })
        // The whole point of the shipped preset: choosing it changes nothing.
        // Compared as applied, so every field a preset carries counts — the
        // monospace face included, where an empty name is the real shipped
        // value (Input Mono Narrow, then Input Mono, then the system face) and
        // a named one would quietly switch it.
        #expect(EditorTheme.default.applying(iowan) == EditorTheme.default)
        // The body face has to *resolve*, not merely decode: one this Mac cannot
        // load falls back silently and the preset would draw as something else.
        #expect(NSFont(name: iowan.fontName, size: 12) != nil)
    }

    /// Choosing a preset writes its values into the `Editor*` keys rather than
    /// being layered at render — which is what leaves `applyTheme` able to set
    /// a font at all.
    @Test("Applying a preset lands in the settings")
    func applyingLandsInSettings() throws {
        try withCleanSlate {
            let helvetica = try #require(
                ThemeStore.shared.fontThemes().first { $0.name == "helvetica-neue" })
            let fonts = FontSettings()
            fonts.apply(preset: helvetica)

            let loaded = EditorTheme.load()
            #expect(loaded.fontName == helvetica.fontName)
            #expect(loaded.monospaceFontName == helvetica.monospaceFontName)
            #expect(abs(Double(loaded.fontSize) - helvetica.fontSize) < 0.0001)
        }
    }

    /// Choosing is not editing. `ThemeStore.save` always writes to the user
    /// directory, so a stray write-back while applying would shadow the bundled
    /// file — the preset would show up as an edited built-in for no reason.
    @Test("Choosing a bundled preset does not shadow it")
    func choosingDoesNotShadow() throws {
        try withCleanSlate {
            let helvetica = try #require(
                ThemeStore.shared.fontThemes().first { $0.name == "helvetica-neue" })
            #expect(ThemeStore.shared.isUserTheme("helvetica-neue") == false)

            FontSettings().apply(preset: helvetica)
            ThemeStore.shared.reload()

            #expect(ThemeStore.shared.isUserTheme("helvetica-neue") == false)
        }
    }

    /// The other direction: an edit made in the Manage sheet is written into
    /// the preset it names.
    @Test("An edit in the sheet writes through to the named preset")
    func editsWriteThrough() throws {
        try withCleanSlate {
            let name = "test-preset-\(UUID().uuidString.prefix(8))"
            let seed = EditorTheme.default.fontTheme(name: name, displayName: "Test")
            try ThemeStore.shared.save(seed)
            defer {
                try? ThemeStore.shared.deleteUserTheme(named: name)
                ThemeStore.shared.reload()
            }

            let fonts = FontSettings()
            fonts.apply(preset: seed)
            fonts.writesPreset = true
            fonts.setLineHeight(1.8)

            let updated = try #require(
                ThemeStore.shared.fontThemes().first { $0.name == name })
            #expect(abs(updated.lineHeight - 1.8) < 0.0001)
            #expect(fonts.matches(updated))
        }
    }

    /// The sheet's edits go to the store, so choosing themes back and forth
    /// has to read them there and not from the list the pane opened with.
    @Test("An edit in the sheet survives choosing another theme and coming back")
    func editSurvivesSwitching() async throws {
        let d = UserDefaults.standard, key = AppSettings.Key.themeFont
        let keys = [key, "EditorFontName", "EditorFontSize", "EditorLineSpacing"]
        let saved = keys.map { ($0, d.object(forKey: $0)) }
        let name = "test-preset-\(UUID().uuidString.prefix(8))"
        defer {
            for (key, value) in saved { d.set(value, forKey: key) }
            try? ThemeStore.shared.deleteUserTheme(named: name)
        }
        let seed = EditorTheme.default.fontTheme(name: name, displayName: "Test")
        try ThemeStore.shared.save(seed)
        d.set(name, forKey: key)
        let fonts = FontSettings()
        let window = NSWindow(contentViewController:
            NSHostingController(rootView: AppearanceSettingsView(fonts: fonts)))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.close() }
        func wait(until done: () -> Bool) async throws {
            for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            #expect(done())
        }
        try await wait { fonts.editingPreset == name }

        fonts.writesPreset = true
        fonts.setStandardSize(31)
        fonts.setLineHeight(1.8)
        d.set("helvetica-neue", forKey: key)
        try await wait { fonts.editingPreset == "helvetica-neue" }
        #expect(fonts.standardFont.pointSize != 31)
        d.set(name, forKey: key)
        try await wait { fonts.editingPreset == name }
        #expect(fonts.standardFont.pointSize == 31)
        #expect(abs(fonts.lineHeight - 1.8) < 0.0001)
    }

    @Test("Renaming a theme keeps the edits made to it")
    func renamingKeepsEdits() throws {
        let name = "test-preset-\(UUID().uuidString.prefix(8))"
        var theme = EditorTheme.default.fontTheme(name: name, displayName: "Test")
        try ThemeStore.shared.save(theme)
        defer { try? ThemeStore.shared.deleteUserTheme(named: name) }
        theme.lineHeight = 1.8
        try ThemeStore.shared.save(theme)
        FontThemesSheet.rename(name, to: "Renamed")
        let renamed = try #require(ThemeStore.shared.fontThemes().first { $0.name == name })
        #expect(renamed.displayName == "Renamed" && renamed.lineHeight == 1.8)
    }

    /// A new theme is "New Theme" until named, numbered past any taken.
    @Test("A new theme's untitled name skips the ones in use")
    func untitledNameSkipsTaken() {
        func theme(_ display: String) -> FontTheme {
            EditorTheme.default.fontTheme(name: display, displayName: display)
        }
        #expect(FontThemesSheet.untitledName(among: [theme("Iowan")]) == "New Theme")
        #expect(FontThemesSheet.untitledName(among: [theme("New Theme"), theme("New Theme 2")])
                == "New Theme 3")
    }

    /// Applying what is already on screen repaints nothing: each repaint
    /// restyles every open document whole.
    @Test("Applying the preset already on screen changes nothing")
    func reapplyingIsANoOp() throws {
        try withCleanSlate {
            let helvetica = try #require(
                ThemeStore.shared.fontThemes().first { $0.name == "helvetica-neue" })
            let fonts = FontSettings()
            fonts.apply(preset: helvetica)
            #expect(fonts.apply(preset: helvetica) == false)
            // A real difference still lands.
            fonts.setLineHeight(2.5)
            #expect(fonts.apply(preset: helvetica) == true)
        }
    }

    /// Line height is stored as a multiple and applied as points, and the
    /// round trip is rarely exact: 6.4pt of spacing at 16pt comes back a bit
    /// off. Re-applying such a preset must still count as no change.
    @Test("A preset whose line height round-trips inexactly still reapplies as no change")
    func inexactLineHeightIsANoOp() {
        withCleanSlate {
            var shipped = EditorTheme.default
            shipped.fontSize = 16
            shipped.lineSpacing = 6.4
            let preset = shipped.fontTheme(name: "probe", displayName: "Probe")
            let fonts = FontSettings()
            fonts.apply(preset: preset)
            #expect(fonts.apply(preset: preset) == false)
        }
    }

    /// An edit in the pane changes only what is on screen: the preset keeps
    /// its values, and the pane reads the difference as Custom.
    @Test("An edit in the pane leaves the preset and diverges from it")
    func paneEditsDiverge() throws {
        try withCleanSlate {
            let name = "test-preset-\(UUID().uuidString.prefix(8))"
            let seed = EditorTheme.default.fontTheme(name: name, displayName: "Test")
            try ThemeStore.shared.save(seed)
            defer {
                try? ThemeStore.shared.deleteUserTheme(named: name)
                ThemeStore.shared.reload()
            }

            let fonts = FontSettings()
            fonts.apply(preset: seed)
            // Every bundled preset too: line height is stored as points and
            // must still read back as the same theme once applied.
            #expect(fonts.matches(seed))
            for preset in ThemeStore.shared.fontThemes() {
                fonts.apply(preset: preset)
                #expect(fonts.matches(preset), "\(preset.name)")
            }

            fonts.apply(preset: seed)
            fonts.setLineHeight(1.8)

            let stored = try #require(
                ThemeStore.shared.fontThemes().first { $0.name == name })
            #expect(stored == seed)
            #expect(!fonts.matches(stored))
        }
    }

    /// The upgrade path. Someone whose fonts differ from the shipped ones must
    /// not have them replaced by a bundled preset on first launch.
    @Test("Changed fonts are captured as a preset rather than dropped")
    func changedFontsAreSeeded() throws {
        try withCleanSlate {
            UserDefaults.standard.set("Courier", forKey: "EditorMonospaceFontName")
            ThemeStore.shared.reload()

            AppSettings.migrateFontThemeSelection()

            let name = AppSettings.fontTheme
            defer {
                try? ThemeStore.shared.deleteUserTheme(named: name)
                ThemeStore.shared.reload()
            }
            #expect(name != AppSettings.DefaultTheme.font)
            let seeded = try #require(ThemeStore.shared.fontThemes().first { $0.name == name })
            #expect(seeded.monospaceFontName == "Courier")
        }
    }

    @Test("Untouched fonts are pointed at the shipped preset")
    func untouchedFontsSelectTheShippedPreset() {
        withCleanSlate {
            AppSettings.migrateFontThemeSelection()
            #expect(AppSettings.fontTheme == AppSettings.DefaultTheme.font)
        }
    }
}
