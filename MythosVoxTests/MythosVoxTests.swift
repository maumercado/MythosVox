import XCTest
@testable import MythosVox

final class MythosVoxTests: XCTestCase {
    func testMigrationsCreateVoiceLibraryTables() throws {
        let repository = makeRepository()

        let tables = try repository.databaseTableNames()

        XCTAssertTrue(tables.contains("presets"))
        XCTAssertTrue(tables.contains("lines"))
        XCTAssertTrue(tables.contains("scripts"))
        XCTAssertTrue(tables.contains("script_lines"))
    }

    func testImportsLegacyPresetsAndSelectionFromIsolatedDefaults() throws {
        let suiteName = "MythosVoxTests-\(UUID().uuidString)"
        let defaults = makeDefaults(suiteName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let selectedID = UUID()
        let presets = [
            VoicePreset(name: "Other"),
            VoicePreset(id: selectedID, name: "Imported", pitchCents: -120),
        ]
        defaults.set(try JSONEncoder().encode(presets), forKey: "voicePresets")
        defaults.set(selectedID.uuidString, forKey: "selectedVoicePresetID")

        let repository = makeRepository(defaults: defaults)
        let snapshot = try repository.loadPresetSnapshot()

        XCTAssertEqual(snapshot.presets.map(\.name), ["Other", "Imported"])
        XCTAssertEqual(snapshot.selectedPresetID, selectedID)
    }

    func testPresetCRUDPersistsChanges() throws {
        let repository = makeRepository()
        _ = try repository.loadPresetSnapshot()

        let preset = VoicePreset(name: "Oracle", pitchCents: 220, ttsLanguage: "en-US")
        try repository.appendPreset(preset)

        var snapshot = try repository.loadPresetSnapshot()
        XCTAssertTrue(snapshot.presets.contains(preset))

        var updatedPreset = preset
        updatedPreset.name = "Oracle Prime"
        try repository.upsertPreset(updatedPreset)

        snapshot = try repository.loadPresetSnapshot()
        XCTAssertTrue(snapshot.presets.contains(updatedPreset))
        XCTAssertFalse(snapshot.presets.contains(preset))

        try repository.deletePreset(id: updatedPreset.id)
        snapshot = try repository.loadPresetSnapshot()
        XCTAssertFalse(snapshot.presets.contains(updatedPreset))
    }

    func testLineSaveAndRespeakBookkeeping() throws {
        var dates = [
            Date(timeIntervalSince1970: 100),
            Date(timeIntervalSince1970: 200),
        ]
        let repository = makeRepository {
            dates.removeFirst()
        }
        let preset = try repository.loadPresetSnapshot().presets[0]

        let line = try repository.saveSpokenLine(
            text: "The gate remembers.",
            presetID: preset.id,
            language: preset.ttsLanguage
        )

        XCTAssertEqual(line.createdAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(line.lastSpokenAt, Date(timeIntervalSince1970: 100))

        let updatedLine = try XCTUnwrap(repository.markLineSpoken(id: line.id))
        XCTAssertEqual(updatedLine.createdAt, line.createdAt)
        XCTAssertEqual(updatedLine.lastSpokenAt, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(try repository.recentLines().first?.id, line.id)
    }

    private func makeDefaults(suiteName: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeRepository(
        defaults: UserDefaults? = nil,
        dateProvider: @escaping () -> Date = { Date() }
    ) -> MythosVoxRepository {
        MythosVoxRepository(
            databaseURL: temporaryDatabaseURL(),
            defaults: defaults,
            dateProvider: dateProvider
        )
    }

    private func temporaryDatabaseURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "MythosVoxTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "MythosVox.sqlite")
    }
}
