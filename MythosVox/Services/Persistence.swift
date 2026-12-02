import Foundation
import GRDB

struct SpokenLine: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    var transcriptRaw: String?
    var presetID: UUID
    var language: String
    var createdAt: Date
    var lastSpokenAt: Date?
}

struct PresetSnapshot: Equatable {
    var presets: [VoicePreset]
    var selectedPresetID: UUID
}

struct MythosVoxRepository {
    private let database: Result<DatabaseQueue, any Error>
    private let defaults: UserDefaults?
    private let dateProvider: () -> Date

    init(
        databaseURL: URL = MythosVoxRepository.defaultDirectoryURL()
            .appending(path: "MythosVox.sqlite"),
        defaults: UserDefaults? = .standard,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        database = Result { try Self.openDatabase(at: databaseURL) }
        self.defaults = defaults
        self.dateProvider = dateProvider
    }

    func loadPresetSnapshot() throws -> PresetSnapshot {
        try importLegacyPresetsIfNeeded()
        try seedPresetsIfNeeded()

        return try database.get().read { db in
            let presets = try fetchPresets(in: db)
            let selectedID = try fetchSelectedPresetID(in: db)
                .flatMap { selectedID in
                    presets.contains { $0.id == selectedID } ? selectedID : nil
                } ?? presets[0].id
            return PresetSnapshot(presets: presets, selectedPresetID: selectedID)
        }
    }

    func upsertPreset(_ preset: VoicePreset) throws {
        try database.get().write { db in
            try write(preset, sortOrder: nil, in: db)
        }
    }

    func appendPreset(_ preset: VoicePreset) throws {
        try database.get().write { db in
            let sortOrder = try Int.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM presets"
            ) ?? 0
            try write(preset, sortOrder: sortOrder, in: db)
        }
    }

    func deletePreset(id: UUID) throws {
        try database.get().write { db in
            try db.execute(
                sql: "DELETE FROM presets WHERE id = ?",
                arguments: [id.uuidString.lowercased()]
            )
        }
    }

    func saveSelectedPresetID(_ id: UUID) throws {
        try database.get().write { db in
            try db.execute(
                sql: """
                INSERT INTO app_state (key, value)
                VALUES ('selected_preset_id', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """,
                arguments: [id.uuidString.lowercased()]
            )
        }
    }

    func recentLines(limit: Int = 8) throws -> [SpokenLine] {
        try database.get().read { db in
            try SpokenLineRow
                .order(Column("last_spoken_at").desc, Column("created_at").desc)
                .limit(limit)
                .fetchAll(db)
                .map(\.line)
        }
    }

    func saveSpokenLine(
        text: String,
        transcriptRaw: String? = nil,
        presetID: UUID,
        language: String
    ) throws -> SpokenLine {
        let now = dateProvider()
        let line = SpokenLine(
            id: UUID(),
            text: text,
            transcriptRaw: transcriptRaw,
            presetID: presetID,
            language: language,
            createdAt: now,
            lastSpokenAt: now
        )

        try database.get().write { db in
            try db.execute(
                sql: """
                INSERT INTO lines
                    (id, text, transcript_raw, preset_id, language, created_at, last_spoken_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    line.id.uuidString.lowercased(),
                    line.text,
                    line.transcriptRaw,
                    line.presetID.uuidString.lowercased(),
                    line.language,
                    line.createdAt,
                    line.lastSpokenAt,
                ]
            )
        }
        return line
    }

    @discardableResult
    func markLineSpoken(id: UUID) throws -> SpokenLine? {
        let now = dateProvider()
        return try database.get().write { db in
            try db.execute(
                sql: "UPDATE lines SET last_spoken_at = ? WHERE id = ?",
                arguments: [now, id.uuidString.lowercased()]
            )
            return try SpokenLineRow
                .filter(Column("id") == id.uuidString.lowercased())
                .fetchOne(db)?
                .line
        }
    }

    func databaseTableNames() throws -> [String] {
        try database.get().read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"
            )
        }
    }

    private func importLegacyPresetsIfNeeded() throws {
        guard let defaults else {
            return
        }

        try database.get().write { db in
            let existingCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM presets") ?? 0
            guard existingCount == 0,
                  let data = defaults.data(forKey: LegacyKeys.presets)
            else {
                return
            }

            let presets = try Self.legacyDecoder.decode([VoicePreset].self, from: data)
            let availablePresets = presets.isEmpty ? VoicePreset.defaults : presets
            for (index, preset) in availablePresets.enumerated() {
                try write(preset, sortOrder: index, in: db)
            }

            let selectedID = defaults.string(forKey: LegacyKeys.selectedPresetID)
                .flatMap(UUID.init(uuidString:))
                .flatMap { id in
                    availablePresets.contains { $0.id == id } ? id : nil
                } ?? availablePresets[0].id
            try writeSelectedPresetID(selectedID, in: db)
        }
    }

    private func seedPresetsIfNeeded() throws {
        try database.get().write { db in
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM presets") ?? 0
            guard count == 0 else {
                return
            }
            for (index, preset) in VoicePreset.defaults.enumerated() {
                try write(preset, sortOrder: index, in: db)
            }
            try writeSelectedPresetID(VoicePreset.defaults[0].id, in: db)
        }
    }

    private func fetchPresets(in db: Database) throws -> [VoicePreset] {
        try PresetRow
            .order(Column("sort_order"), Column("name"))
            .fetchAll(db)
            .map(\.preset)
    }

    private func fetchSelectedPresetID(in db: Database) throws -> UUID? {
        try String.fetchOne(
            db,
            sql: "SELECT value FROM app_state WHERE key = 'selected_preset_id'"
        ).flatMap(UUID.init(uuidString:))
    }

    private func write(
        _ preset: VoicePreset,
        sortOrder: Int?,
        in db: Database
    ) throws {
        let resolvedSortOrder = try sortOrder ?? Int.fetchOne(
            db,
            sql: "SELECT sort_order FROM presets WHERE id = ?",
            arguments: [preset.id.uuidString.lowercased()]
        ) ?? 0

        try db.execute(
            sql: """
            INSERT INTO presets
                (id, name, pitch_cents, distortion_mix, reverb_mix, tts_voice, tts_rate, tts_language, sort_order)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                pitch_cents = excluded.pitch_cents,
                distortion_mix = excluded.distortion_mix,
                reverb_mix = excluded.reverb_mix,
                tts_voice = excluded.tts_voice,
                tts_rate = excluded.tts_rate,
                tts_language = excluded.tts_language,
                sort_order = excluded.sort_order
            """,
            arguments: [
                preset.id.uuidString.lowercased(),
                preset.name,
                preset.pitchCents,
                preset.distortionMix,
                preset.reverbMix,
                preset.ttsVoice,
                preset.ttsRate,
                preset.ttsLanguage,
                resolvedSortOrder,
            ]
        )
    }

    private func writeSelectedPresetID(_ id: UUID, in db: Database) throws {
        try db.execute(
            sql: """
            INSERT INTO app_state (key, value)
            VALUES ('selected_preset_id', ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """,
            arguments: [id.uuidString.lowercased()]
        )
    }

    private static func openDatabase(at url: URL) throws -> DatabaseQueue {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let queue = try DatabaseQueue(path: url.path)
        try migrator.migrate(queue)
        return queue
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_voice_library") { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")

            try db.create(table: "presets") { table in
                table.primaryKey("id", .text)
                table.column("name", .text).notNull()
                table.column("pitch_cents", .double).notNull()
                table.column("distortion_mix", .double).notNull()
                table.column("reverb_mix", .double).notNull()
                table.column("tts_voice", .text)
                table.column("tts_rate", .double).notNull()
                table.column("tts_language", .text).notNull()
                table.column("sort_order", .integer).notNull().indexed()
            }

            try db.create(table: "lines") { table in
                table.primaryKey("id", .text)
                table.column("text", .text).notNull()
                table.column("transcript_raw", .text)
                table.column("preset_id", .text)
                    .notNull()
                    .indexed()
                    .references("presets", onDelete: .restrict)
                table.column("language", .text).notNull()
                table.column("created_at", .datetime).notNull().indexed()
                table.column("last_spoken_at", .datetime).indexed()
            }

            try db.create(table: "scripts") { table in
                table.primaryKey("id", .text)
                table.column("name", .text).notNull()
                table.column("created_at", .datetime).notNull()
            }

            try db.create(table: "script_lines") { table in
                table.column("script_id", .text)
                    .notNull()
                    .references("scripts", onDelete: .cascade)
                table.column("line_id", .text)
                    .notNull()
                    .references("lines", onDelete: .cascade)
                table.column("position", .integer).notNull()
                table.primaryKey(["script_id", "position"])
            }

            try db.create(table: "app_state") { table in
                table.primaryKey("key", .text)
                table.column("value", .text).notNull()
            }
        }
        return migrator
    }

    private static var legacyDecoder: JSONDecoder {
        JSONDecoder()
    }

    static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "MythosVox", directoryHint: .isDirectory)
    }

    private enum LegacyKeys {
        static let presets = "voicePresets"
        static let selectedPresetID = "selectedVoicePresetID"
    }
}

private struct PresetRow: FetchableRecord, TableRecord {
    static let databaseTableName = "presets"

    let preset: VoicePreset

    init(row: Row) throws {
        preset = VoicePreset(
            id: UUID(uuidString: row["id"])!,
            name: row["name"],
            pitchCents: Float(row["pitch_cents"] as Double),
            distortionMix: Float(row["distortion_mix"] as Double),
            reverbMix: Float(row["reverb_mix"] as Double),
            ttsVoice: row["tts_voice"],
            ttsRate: Float(row["tts_rate"] as Double),
            ttsLanguage: row["tts_language"]
        )
    }
}

private struct SpokenLineRow: FetchableRecord, TableRecord {
    static let databaseTableName = "lines"

    let line: SpokenLine

    init(row: Row) throws {
        line = SpokenLine(
            id: UUID(uuidString: row["id"])!,
            text: row["text"],
            transcriptRaw: row["transcript_raw"],
            presetID: UUID(uuidString: row["preset_id"])!,
            language: row["language"],
            createdAt: row["created_at"],
            lastSpokenAt: row["last_spoken_at"]
        )
    }
}
