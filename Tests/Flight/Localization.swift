// Offline unit tests for AppLanguage persistence, system locale resolution,
// and immediate bundle switching without restart.
import Foundation

@main struct LocalizationChecks {
    static var count = 0

    static func check(_ ok: Bool, _ name: String) {
        precondition(ok, name)
        count += 1
    }

    @MainActor static func main() throws {
        // 1. System preferred language resolution
        check(AppLanguage.resolveSystemCode(["ja-JP", "en-US"]) == "ja", "ja-JP resolves to ja")
        check(AppLanguage.resolveSystemCode(["ja"]) == "ja", "ja resolves to ja")
        check(AppLanguage.resolveSystemCode(["en-US", "ja-JP"]) == "en", "en-US first resolves to en")
        check(AppLanguage.resolveSystemCode(["fr-FR", "ja-JP"]) == "ja", "falls through unsupported language to ja")
        check(AppLanguage.resolveSystemCode(["de-DE", "fr-FR"]) == "en", "falls back to en when neither ja nor en")
        check(AppLanguage.resolveSystemCode([]) == "en", "empty list falls back to en")

        // 2. Persistence in isolated UserDefaults suite
        let suiteName = "jp.studiolouis.museghost.l10n.test"
        let store = UserDefaults(suiteName: suiteName)!
        store.removePersistentDomain(forName: suiteName)
        defer { store.removePersistentDomain(forName: suiteName) }

        check(AppLanguage.read(from: store) == .system, "default language is .system")
        AppLanguage.write(.ja, to: store)
        check(AppLanguage.read(from: store) == .ja, "persists .ja")
        AppLanguage.write(.en, to: store)
        check(AppLanguage.read(from: store) == .en, "persists .en")
        AppLanguage.write(.system, to: store)
        check(AppLanguage.read(from: store) == .system, "resets cleanly to .system")

        // 3. Synthetic .lproj bundle lookup & immediate switching
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("museghost-l10n-\(UUID().uuidString).bundle", isDirectory: true)
        let enDir = tempRoot.appendingPathComponent("en.lproj", isDirectory: true)
        let jaDir = tempRoot.appendingPathComponent("ja.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: jaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let enStrings = """
        "Allow" = "Allow";
        "Don’t Allow" = "Don’t Allow";
        "Settings" = "Settings";
        """
        let jaStrings = """
        "Allow" = "許可";
        "Don’t Allow" = "許可しない";
        "Settings" = "設定";
        """
        try enStrings.write(to: enDir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        try jaStrings.write(to: jaDir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)

        let bundle = Bundle(url: tempRoot)!
        check(GhostL10n.tr("Allow", code: "en", bundle: bundle) == "Allow", "en Allow lookup")
        check(GhostL10n.tr("Allow", code: "ja", bundle: bundle) == "許可", "ja Allow lookup")
        check(GhostL10n.tr("Don’t Allow", code: "ja", bundle: bundle) == "許可しない", "ja Don't Allow lookup")
        check(GhostL10n.tr("Unknown key", code: "ja", bundle: bundle) == "Unknown key", "missing key falls back to key")

        // 4. AppLanguageStore immediate selection + notification
        let saved = AppLanguage.current
        defer {
            AppLanguageStore.shared.select(saved)
        }
        var notified: AppLanguage?
        let token = NotificationCenter.default.addObserver(
            forName: AppLanguageStore.didChangeNotification,
            object: nil,
            queue: nil
        ) { note in
            notified = note.object as? AppLanguage
        }
        defer { NotificationCenter.default.removeObserver(token) }

        AppLanguageStore.shared.select(.ja)
        check(GhostL10n.tr("Settings", bundle: bundle) == "設定", "immediate switch to ja")
        check(AppLanguageStore.shared.locale.identifier == "ja", "locale updates to ja")
        check(AppLanguage.ja.preferredVoiceLocale == "ja-JP", "ja voice hint")
        check(AppLanguage.ja.speechLocaleIdentifier == "ja-JP", "ja speech locale")
        check(notified == .ja || saved == .ja, "change notification fired for ja")

        AppLanguageStore.shared.select(.en)
        check(GhostL10n.tr("Settings", bundle: bundle) == "Settings", "immediate switch to en")
        check(AppLanguageStore.shared.locale.identifier == "en", "locale updates to en")
        check(AppLanguage.en.preferredVoiceLocale == "en-US", "en voice hint")
        check(AppLanguage.en.speechLocaleIdentifier == "en-US", "en speech locale")
        check(notified == .en, "change notification fired for en")

        AppLanguageStore.shared.select(.system)
        check(AppLanguage.system.preferredVoiceLocale == nil, "system voice hint is nil")
        check(["ja-JP", "en-US"].contains(AppLanguage.system.speechLocaleIdentifier), "system speech locale resolves to ja-JP or en-US")

        print("Passed \(count) localization checks.")
    }
}
