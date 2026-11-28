@testable import CS2MetalKit
import Foundation
import Testing

struct LocalizationTests {
    let resources = launcherRoot.appendingPathComponent("Resources")

    func table(_ language: String) -> [String: String] {
        Localizer.load(resources.appendingPathComponent("\(language).lproj/Localizable.strings"))
    }

    func specifiers(_ s: String) -> [String] {
        s.matches(of: /%(?:ld|d|@|%)/).map { String($0.output) }
    }

    @Test func everyLanguageHasEveryKeyWithTheSameSpecifiers() {
        let english = table("en")
        let portuguese = table("pt-BR")
        #expect(english.count > 150)
        #expect(Set(english.keys) == Set(portuguese.keys), "keys differ: \(Set(english.keys).symmetricDifference(portuguese.keys).sorted())")
        for (key, value) in english {
            #expect(specifiers(value) == specifiers(portuguese[key] ?? ""), "\(key)")
        }
    }

    @Test func everyKeyTheSourcesUseExists() throws {
        let english = table("en")
        let sources = launcherRoot.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        var used = Set<String>()
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /L\("([a-zA-Z0-9_.]+)"/) { used.insert(String(match.1)) }
        }
        #expect(used.count > 150)
        #expect(used.subtracting(english.keys).isEmpty, "missing: \(used.subtracting(english.keys).sorted())")
        #expect(Set(english.keys).subtracting(used).isEmpty, "unused: \(Set(english.keys).subtracting(used).sorted())")
    }

    @Test func theSystemLanguageResolvesToPortugueseOrEnglish() {
        #expect(AppLanguage.system.resolved(preferred: ["pt-BR", "en"]) == .portuguese)
        #expect(AppLanguage.system.resolved(preferred: ["pt-PT"]) == .portuguese)
        #expect(AppLanguage.system.resolved(preferred: ["de-DE", "en-GB"]) == .english)
        #expect(AppLanguage.system.resolved(preferred: ["ja"]) == .english)
        #expect(AppLanguage.english.resolved(preferred: ["pt-BR"]) == .english)
    }

    @Test func aMissingTranslationFallsBackToEnglish() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (lang, body) in [("en", "\"a\" = \"A\";\n\"b\" = \"B %@\";"), ("pt-BR", "\"a\" = \"Á\";")] {
            let folder = dir.appendingPathComponent("\(lang).lproj")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try body.write(to: folder.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        let localizer = Localizer()
        localizer.configure(resources: dir, language: .portuguese)
        #expect(localizer.string("a") == "Á")
        #expect(localizer.string("b") == "B %@")
        #expect(localizer.string("c") == "c")
    }
}
