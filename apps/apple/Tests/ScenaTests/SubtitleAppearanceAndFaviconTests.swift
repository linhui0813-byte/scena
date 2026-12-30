import AppKit
import CoreGraphics
import Foundation
import LibraryPlugin
@testable import ScenaApp
import ScenaDesignSystem
@testable import ScenaEngine
import Testing

@Suite("Subtitle Appearance Studio & Normalized Favicon Tests")
struct SubtitleAppearanceAndFaviconTests {
    @Test("SubtitleAppearance defaults match Spina contract defaults exactly")
    func defaultsMatchContracts() {
        let def = SubtitleAppearance.default
        #expect(def.fontSize == ScenaTokens.Defaults.subtitleFontSize)
        #expect(def.fontFamily.rawValue == ScenaTokens.Defaults.subtitleFontFamily)
        #expect(def.fontWeight.rawValue == ScenaTokens.Defaults.subtitleFontWeight)
        #expect(def.textColor.rawValue == ScenaTokens.Defaults.subtitleTextColor)
        #expect(def.backdropStyle.rawValue == ScenaTokens.Defaults.subtitleBackdropStyle)
        #expect(def.verticalPosition.rawValue == ScenaTokens.Defaults.subtitleVerticalPosition)
        #expect(def.verticalMarginPercent == ScenaTokens.Defaults.subtitleVerticalMarginPercent)
        #expect(def.fontSize == 34)
        #expect(def.backdropStyle == .cinemaShadow)
        #expect(def.matchingSizePreset == .medium)
    }

    @Test("SubtitleAppearance clamps fontSize, verticalMarginPercent, viewport scaling, and Mini-Player scaling")
    func clampingAndScaling() {
        let low = SubtitleAppearance(fontSize: 4, verticalMarginPercent: -5)
        #expect(low.fontSize == 18)
        #expect(low.verticalMarginPercent == 2)

        let high = SubtitleAppearance(fontSize: 200, verticalMarginPercent: 95)
        #expect(high.fontSize == 64)
        #expect(high.verticalMarginPercent == 20)

        let nonFinite = SubtitleAppearance(fontSize: .nan, verticalMarginPercent: .infinity)
        #expect(nonFinite.fontSize == 34)
        #expect(nonFinite.verticalMarginPercent == 5)

        let standard = SubtitleAppearance.default
        #expect(abs(standard.scaledFontSize(forStageHeight: 760) - 34) < 0.01)
        #expect(standard.scaledFontSize(forStageHeight: 120) == 16)
        #expect(standard.scaledFontSize(forStageHeight: 4000) == 96)

        #expect(abs(standard.compactMiniPlayerFontSize() - 12.24) < 0.01)
        #expect(SubtitleAppearance(fontSize: 18).compactMiniPlayerFontSize() == 11)
        #expect(SubtitleAppearance(fontSize: 64).compactMiniPlayerFontSize() == 16)
    }

    @Test("SubtitleAppearance decodes unknown enums safely and clamps out-of-range values")
    func resilientDecoding() throws {
        let json = """
        {
          "fontSize": 999,
          "fontFamily": "comicSans",
          "fontWeight": "ultraBlack",
          "textColor": "neonPink",
          "backdropStyle": "legacyBox",
          "verticalPosition": "middle",
          "verticalMarginPercent": 0.5
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SubtitleAppearance.self, from: json)
        #expect(decoded.fontSize == 64)
        #expect(decoded.fontFamily == .system)
        #expect(decoded.fontWeight == .semibold)
        #expect(decoded.textColor == .white)
        #expect(decoded.backdropStyle == .cinemaShadow)
        #expect(decoded.verticalPosition == .bottom)
        #expect(decoded.verticalMarginPercent == 2)
    }

    @Test("AppModel persists SubtitleAppearance, resizes ±2pt with OSD, and resets cleanly")
    @MainActor
    func appModelPersistenceAndResize() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-sub-style-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-sub-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(model.subtitleAppearance == .default)

        model.adjustSubtitleFontSize(by: 2)
        #expect(model.subtitleAppearance.fontSize == 36)
        #expect(model.osdMessage?.text == "Subtitle Size: 36pt")

        model.subtitleAppearance.fontFamily = .pingFangSC
        model.subtitleAppearance.textColor = .cinemaYellow
        model.subtitleAppearance.backdropStyle = .translucentPill
        model.subtitleAppearance.verticalPosition = .top
        model.subtitleAppearance.verticalMarginPercent = 12

        // Reload fresh AppModel against same UserDefaults
        let reloaded = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(reloaded.subtitleAppearance.fontSize == 36)
        #expect(reloaded.subtitleAppearance.fontFamily == .pingFangSC)
        #expect(reloaded.subtitleAppearance.textColor == .cinemaYellow)
        #expect(reloaded.subtitleAppearance.backdropStyle == .translucentPill)
        #expect(reloaded.subtitleAppearance.verticalPosition == .top)
        #expect(reloaded.subtitleAppearance.verticalMarginPercent == 12)

        reloaded.resetSubtitleAppearance()
        #expect(reloaded.subtitleAppearance == .default)
        #expect(reloaded.osdMessage?.text == "Subtitle Style Reset")
    }
}
