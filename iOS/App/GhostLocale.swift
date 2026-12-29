// MuseGhost: in-app UI language selection (System / 日本語 / English) and
// bundle-backed localization helper shared by iPhone and Mac targets.
// Apache-2.0.
import Combine
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// User-selectable UI language for MuseGhost on iOS and macOS.
/// Default is `.system`, which follows the OS preferred languages and falls back to English.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case ja
    case en

    static let storageKey = "museghost.language"

    var id: Self { self }

    /// Native option label for pickers so every option stays recognizable in any UI language.
    var displayName: String {
        switch self {
        case .system: return GhostL10n.tr("System")
        case .ja: return "日本語"
        case .en: return "English"
        }
    }

    /// Concrete `.lproj` localization code (`"ja"` or `"en"`).
    var resolvedCode: String {
        switch self {
        case .ja: return "ja"
        case .en: return "en"
        case .system: return Self.resolveSystemCode(Locale.preferredLanguages)
        }
    }

    /// SwiftUI `Locale` injected via `.environment(\.locale, ...)` for immediate re-render.
    var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .ja: return Locale(identifier: "ja")
        case .en: return Locale(identifier: "en")
        }
    }

    /// BCP-47 voice language hint when the owner explicitly selects a UI language.
    /// Returns `nil` for `.system` so callers fall back to `Locale.preferredLanguages`.
    var preferredVoiceLocale: String? {
        switch self {
        case .system: return nil
        case .ja: return "ja-JP"
        case .en: return "en-US"
        }
    }

    /// Concrete BCP-47 locale identifier for on-device speech recognition (`ja-JP` or `en-US`).
    var speechLocaleIdentifier: String {
        resolvedCode == "ja" ? "ja-JP" : "en-US"
    }

    static func resolveSystemCode(_ preferredLanguages: [String]) -> String {
        for tag in preferredLanguages {
            let lower = tag.lowercased()
            if lower == "ja" || lower.hasPrefix("ja-") || lower.hasPrefix("ja_") {
                return "ja"
            }
            if lower == "en" || lower.hasPrefix("en-") || lower.hasPrefix("en_") {
                return "en"
            }
        }
        return "en"
    }

    static func read(from store: UserDefaults = .standard) -> AppLanguage {
        guard let raw = store.string(forKey: storageKey),
              let parsed = AppLanguage(rawValue: raw) else {
            return .system
        }
        return parsed
    }

    static func write(_ value: AppLanguage, to store: UserDefaults = .standard) {
        if value == .system {
            store.removeObject(forKey: storageKey)
        } else {
            store.set(value.rawValue, forKey: storageKey)
        }
    }

    static var current: AppLanguage {
        get { read() }
        set { write(newValue) }
    }
}

/// Observable store driving immediate in-app language changes without restarting.
@MainActor final class AppLanguageStore: ObservableObject {
    static let shared = AppLanguageStore()
    static let didChangeNotification = Notification.Name("museghost.language.didChange")

    private(set) var selection: AppLanguage

    private init() {
        self.selection = AppLanguage.current
    }

    func select(_ next: AppLanguage) {
        guard next != selection else { return }
        AppLanguage.current = next
        GhostL10n.invalidateCache()
        objectWillChange.send()
        selection = next
        NotificationCenter.default.post(name: Self.didChangeNotification, object: next)
    }

    var locale: Locale { selection.locale }
    var resolvedCode: String { selection.resolvedCode }
    var bundle: Bundle { GhostL10n.bundle(for: selection.resolvedCode) }
}

#if canImport(SwiftUI)
extension AppLanguageStore {
    var binding: Binding<AppLanguage> {
        Binding(get: { self.selection }, set: { self.select($0) })
    }
}
#endif

/// Synchronous, thread-safe `.lproj` lookup that honors `AppLanguage` immediately at runtime.
enum GhostL10n {
    private static let lock = NSLock()
    private static var cachedCode: String?
    private static var cachedBundle: Bundle?

    static func invalidateCache() {
        lock.withLock {
            cachedCode = nil
            cachedBundle = nil
        }
    }

    static var activeCode: String {
        AppLanguage.current.resolvedCode
    }

    static var activeBundle: Bundle {
        bundle(for: activeCode)
    }

    static func bundle(for code: String, in base: Bundle = .main) -> Bundle {
        if base === Bundle.main {
            return lock.withLock {
                if cachedCode == code, let cachedBundle {
                    return cachedBundle
                }
                let resolved = resolveBundle(code: code, in: base)
                cachedCode = code
                cachedBundle = resolved
                return resolved
            }
        }
        return resolveBundle(code: code, in: base)
    }

    private static func resolveBundle(code: String, in base: Bundle) -> Bundle {
        if let path = base.path(forResource: code, ofType: "lproj"),
           let sub = Bundle(path: path) {
            return sub
        }
        if code != "en",
           let fallbackPath = base.path(forResource: "en", ofType: "lproj"),
           let sub = Bundle(path: fallbackPath) {
            return sub
        }
        return base
    }

    /// Translates `key` using the currently active `AppLanguage` `.lproj` bundle.
    /// Falls back to `defaultValue` (or `key`) when running without bundled resources.
    static func tr(_ key: String, default defaultValue: String? = nil, bundle base: Bundle = .main) -> String {
        let fallback = defaultValue ?? key
        let resolved = bundle(for: activeCode, in: base)
        return resolved.localizedString(forKey: key, value: fallback, table: nil)
    }

    /// Translates `key` for an explicit language code (useful in tests).
    static func tr(_ key: String, code: String, default defaultValue: String? = nil, bundle base: Bundle = .main) -> String {
        let fallback = defaultValue ?? key
        let resolved = bundle(for: code, in: base)
        return resolved.localizedString(forKey: key, value: fallback, table: nil)
    }

    /// Translates a `printf`-style format key and formats it with the active locale.
    static func format(_ key: String, _ args: CVarArg...) -> String {
        let template = tr(key)
        return String(format: template, locale: AppLanguage.current.locale, arguments: args)
    }
}
