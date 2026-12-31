import Foundation
@testable import ScenaApp
import ScenaDesignSystem
import Testing

@Suite("UI Language Switcher")
struct UILanguageSwitcherTests {
    private static func makeSyntheticBundle() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-lang-bundle-\(UUID().uuidString)", isDirectory: true)
        let enDir = root.appendingPathComponent("en.lproj", isDirectory: true)
        let zhDir = root.appendingPathComponent("zh-Hans.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zhDir, withIntermediateDirectories: true)

        let enStrings = """
        "settings.language" = "Language";
        "nav.library" = "Library";
        """
        let zhStrings = """
        "settings.language" = "语言";
        "nav.library" = "媒体库";
        """
        try enStrings.write(to: enDir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        try zhStrings.write(to: zhDir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        return root
    }

    @Test("UILanguageOption.parse handles canonical and regional tags safely")
    func parseLanguageTags() {
        #expect(UILanguageOption.parse("en") == .english)
        #expect(UILanguageOption.parse("en-US") == .english)
        #expect(UILanguageOption.parse("en_GB") == .english)
        #expect(UILanguageOption.parse("zh") == .simplifiedChinese)
        #expect(UILanguageOption.parse("zh-Hans") == .simplifiedChinese)
        #expect(UILanguageOption.parse("zh-CN") == .simplifiedChinese)
        #expect(UILanguageOption.parse("zh_CN") == .simplifiedChinese)
        #expect(UILanguageOption.parse("zh-Hant") == .system)
        #expect(UILanguageOption.parse("system") == .system)
        #expect(UILanguageOption.parse("fr") == .system)
        #expect(UILanguageOption.parse(nil) == .system)
        #expect(UILanguageOption.parse("  ") == .system)
    }

    @Test("ScenaLocalized switches live between en.lproj and zh-Hans.lproj")
    func liveBundleSwitch() throws {
        let root = try Self.makeSyntheticBundle()
        defer {
            ScenaLocalized.setLanguageOverride(.system)
            try? FileManager.default.removeItem(at: root)
        }
        let bundle = try #require(Bundle(url: root))

        ScenaLocalized.setLanguageOverride(.english, bundle: bundle)
        #expect(ScenaLocalized.languageOverride == .english)
        #expect(ScenaLocalized.settingsLanguage == "Language")
        #expect(ScenaLocalized.navLibrary == "Library")

        ScenaLocalized.setLanguageOverride(.simplifiedChinese, bundle: bundle)
        #expect(ScenaLocalized.languageOverride == .simplifiedChinese)
        #expect(ScenaLocalized.settingsLanguage == "语言")
        #expect(ScenaLocalized.navLibrary == "媒体库")
    }

    @MainActor
    @Test("AppModel persists scena.uiLanguage, bumps revision, and honors --language flag")
    func appModelPersistenceAndLaunchFlag() throws {
        let suiteName = "com.scenaplayer.tests.lang.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-lang-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer {
            ScenaLocalized.setLanguageOverride(.system)
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmp)
        }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(model.uiLanguage == .system)
        let rev0 = model.languageRevision

        model.uiLanguage = .simplifiedChinese
        #expect(defaults.string(forKey: AppModel.uiLanguageDefaultsKey) == "zh-Hans")
        #expect(defaults.stringArray(forKey: "AppleLanguages") == ["zh-Hans"])
        #expect(model.languageRevision == rev0 &+ 1)
        #expect(ScenaLocalized.languageOverride == .simplifiedChinese)

        model.uiLanguage = .system
        #expect(defaults.string(forKey: AppModel.uiLanguageDefaultsKey) == "system")
        #expect(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] == nil)
        #expect(ScenaLocalized.languageOverride == .system)

        let launched = AppModel(arguments: ["scena", "--language", "zh-Hans"], appSupportDir: tmp, userDefaults: defaults)
        #expect(launched.uiLanguage == .simplifiedChinese)
        #expect(defaults.string(forKey: AppModel.uiLanguageDefaultsKey) == "zh-Hans")
        #expect(ScenaLocalized.languageOverride == .simplifiedChinese)
    }
}
