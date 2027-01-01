import Foundation
import GRDB

struct MeetingSearchHit: Equatable, Sendable {
    let meeting: Meeting
    let matchedSegmentID: String?
    let matchedSnippet: String?
    let matchedStartSeconds: Double?
    let matchedSpeaker: String?
    var related = false
}

struct AppDatabase: Sendable {
    let writer: any DatabaseWriter

    init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    static func open() throws -> AppDatabase {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = support.appendingPathComponent("Granipa", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var config = Configuration()
        config.busyMode = .timeout(5.0)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            try db.execute(sql: "PRAGMA cache_size = -16000")
            try db.execute(sql: "PRAGMA mmap_size = 67108864")
        }
        let pool = try DatabasePool(
            path: dir.appendingPathComponent("granipa.sqlite").path,
            configuration: config)
        return try AppDatabase(writer: pool)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "meeting") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("startedAt", .datetime)
                t.column("endedAt", .datetime)
                t.column("language", .text).notNull()
                t.column("status", .text).notNull()
                t.column("notesMarkdown", .text).notNull()
                t.column("enhancedNotesMarkdown", .text)
                t.column("summary", .text)
                t.column("actionItemsJSON", .text)
                t.column("emailDraft", .text)
                t.column("templateID", .text)
                t.column("calendarEventID", .text)
                t.column("audioMicPath", .text)
                t.column("audioSystemPath", .text)
            }
            try db.create(table: "transcriptSegment") { t in
                t.primaryKey("id", .text)
                t.column("meetingID", .text).notNull().indexed()
                    .references("meeting", onDelete: .cascade)
                t.column("channel", .text).notNull()
                t.column("speaker", .text).notNull()
                t.column("text", .text).notNull()
                t.column("startSeconds", .double).notNull()
                t.column("endSeconds", .double).notNull()
                t.column("isFinal", .boolean).notNull()
            }
        }
        migrator.registerMigration("v2-templates") { db in
            try db.create(table: "meetingTemplate") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("prompt", .text).notNull()
                t.column("isBuiltin", .boolean).notNull()
            }
            for template in MeetingTemplate.builtins {
                try template.insert(db)
            }
        }
        migrator.registerMigration("v3-webhooks") { db in
            try db.create(table: "webhook") { t in
                t.primaryKey("id", .text)
                t.column("url", .text).notNull()
                t.column("secret", .text).notNull()
                t.column("events", .text).notNull()
                t.column("enabled", .boolean).notNull()
            }
            try db.create(table: "webhookDelivery") { t in
                t.primaryKey("id", .text)
                t.column("webhookID", .text).notNull().indexed()
                    .references("webhook", onDelete: .cascade)
                t.column("event", .text).notNull()
                t.column("payload", .text).notNull()
                t.column("attempts", .integer).notNull()
                t.column("nextAttemptAt", .datetime).notNull()
                t.column("status", .text).notNull()
            }
        }
        migrator.registerMigration("v4-folders") { db in
            try db.create(table: "folder") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("team", .text)
                t.column("position", .integer).notNull().defaults(to: 0)
            }
            try db.alter(table: "meeting") { t in
                t.add(column: "folderID", .text).references("folder", onDelete: .setNull)
            }
        }
        migrator.registerMigration("v5-clipboard") { db in
            try db.create(table: "clipboardItem") { t in
                t.primaryKey("id", .text)
                t.column("type", .text).notNull()
                t.column("textContent", .text)
                t.column("imagePath", .text)
                t.column("sourceApp", .text)
                t.column("createdAt", .datetime).notNull().indexed()
                t.column("sizeBytes", .integer)
                t.column("width", .integer)
                t.column("height", .integer)
            }
        }
        // Refreshes builtin template prompts and adds new builtins; upsert keeps
        // user-created templates untouched.
        migrator.registerMigration("v6-template-refresh") { db in
            for template in MeetingTemplate.builtins {
                try template.save(db)
            }
        }
        migrator.registerMigration("v7-template-house-style") { db in
            for template in MeetingTemplate.builtins {
                try template.save(db)
            }
        }
        migrator.registerMigration("v8-dictation-history") { db in
            try db.create(table: "dictationEntry") { t in
                t.primaryKey("id", .text)
                t.column("text", .text).notNull()
                t.column("createdAt", .datetime).notNull().indexed()
                t.column("durationSeconds", .double).notNull()
                t.column("wordCount", .integer).notNull()
                t.column("sourceApp", .text)
            }
        }
        migrator.registerMigration("v9-transcript-word-timings") { db in
            try db.alter(table: "transcriptSegment") { t in
                t.add(column: "words", .text)
            }
        }
        migrator.registerMigration("v9-perf-indexes") { db in
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_meeting_createdAt
                    ON meeting(createdAt DESC);
                CREATE INDEX IF NOT EXISTS idx_meeting_folderID
                    ON meeting(folderID);
                CREATE INDEX IF NOT EXISTS idx_transcriptSegment_meeting_final_start
                    ON transcriptSegment(meetingID, isFinal, startSeconds);
                CREATE INDEX IF NOT EXISTS idx_transcriptSegment_meeting_channel
                    ON transcriptSegment(meetingID, channel);
                CREATE INDEX IF NOT EXISTS idx_webhookDelivery_status_nextAttempt
                    ON webhookDelivery(status, nextAttemptAt);
                CREATE INDEX IF NOT EXISTS idx_dictationEntry_createdAt_id
                    ON dictationEntry(createdAt DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_dictationEntry_sourceApp_createdAt
                    ON dictationEntry(sourceApp, createdAt DESC);
                CREATE INDEX IF NOT EXISTS idx_clipboardItem_type_createdAt
                    ON clipboardItem(type, createdAt DESC);
                """)
        }
        migrator.registerMigration("v10-fts5-search") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS meeting_fts USING fts5(
                    meetingID UNINDEXED,
                    title,
                    summary,
                    notesMarkdown,
                    enhancedNotesMarkdown,
                    tokenize = 'unicode61 remove_diacritics 2'
                );
                CREATE VIRTUAL TABLE IF NOT EXISTS segment_fts USING fts5(
                    segmentID UNINDEXED,
                    meetingID UNINDEXED,
                    text,
                    startSeconds UNINDEXED,
                    tokenize = 'unicode61 remove_diacritics 2'
                );

                CREATE TRIGGER IF NOT EXISTS meeting_fts_ai AFTER INSERT ON meeting BEGIN
                    DELETE FROM meeting_fts WHERE meetingID = new.id;
                    INSERT INTO meeting_fts(meetingID, title, summary, notesMarkdown, enhancedNotesMarkdown)
                    VALUES (new.id, new.title, COALESCE(new.summary, ''), new.notesMarkdown, COALESCE(new.enhancedNotesMarkdown, ''));
                END;
                CREATE TRIGGER IF NOT EXISTS meeting_fts_au AFTER UPDATE ON meeting BEGIN
                    DELETE FROM meeting_fts WHERE meetingID = old.id;
                    INSERT INTO meeting_fts(meetingID, title, summary, notesMarkdown, enhancedNotesMarkdown)
                    VALUES (new.id, new.title, COALESCE(new.summary, ''), new.notesMarkdown, COALESCE(new.enhancedNotesMarkdown, ''));
                END;
                CREATE TRIGGER IF NOT EXISTS meeting_fts_ad AFTER DELETE ON meeting BEGIN
                    DELETE FROM meeting_fts WHERE meetingID = old.id;
                    DELETE FROM segment_fts WHERE meetingID = old.id;
                END;

                CREATE TRIGGER IF NOT EXISTS segment_fts_ai AFTER INSERT ON transcriptSegment BEGIN
                    DELETE FROM segment_fts WHERE segmentID = new.id;
                    INSERT INTO segment_fts(segmentID, meetingID, text, startSeconds)
                    VALUES (new.id, new.meetingID, new.text, new.startSeconds);
                END;
                CREATE TRIGGER IF NOT EXISTS segment_fts_au AFTER UPDATE ON transcriptSegment BEGIN
                    DELETE FROM segment_fts WHERE segmentID = old.id;
                    INSERT INTO segment_fts(segmentID, meetingID, text, startSeconds)
                    VALUES (new.id, new.meetingID, new.text, new.startSeconds);
                END;
                CREATE TRIGGER IF NOT EXISTS segment_fts_ad AFTER DELETE ON transcriptSegment BEGIN
                    DELETE FROM segment_fts WHERE segmentID = old.id;
                END;

                INSERT INTO meeting_fts(meetingID, title, summary, notesMarkdown, enhancedNotesMarkdown)
                SELECT id, title, COALESCE(summary, ''), notesMarkdown, COALESCE(enhancedNotesMarkdown, '')
                FROM meeting;

                INSERT INTO segment_fts(segmentID, meetingID, text, startSeconds)
                SELECT id, meetingID, text, startSeconds
                FROM transcriptSegment;
                """)
        }
        migrator.registerMigration("v11-voiceprints") { db in
            try db.create(table: "speakerVoiceprint") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("embedding", .blob).notNull()
                t.column("sampleCount", .integer).notNull().defaults(to: 1)
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "meetingSpeakerEmbedding") { t in
                t.column("meetingID", .text).notNull()
                    .references("meeting", onDelete: .cascade)
                t.column("speakerLabel", .text).notNull()
                t.column("embedding", .blob).notNull()
                t.primaryKey(["meetingID", "speakerLabel"])
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_speakerVoiceprint_name
                    ON speakerVoiceprint(name COLLATE NOCASE);
                """)
        }
        migrator.registerMigration("v12-ask-history") { db in
            try db.create(table: "askThread") { t in
                t.primaryKey("id", .text)
                t.column("scopeKey", .text).notNull()
                t.column("meetingID", .text)
                    .references("meeting", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("scopeTitle", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "askMessage") { t in
                t.primaryKey("id", .text)
                t.column("threadID", .text).notNull()
                    .references("askThread", onDelete: .cascade)
                t.column("question", .text).notNull()
                t.column("answer", .text).notNull()
                t.column("citationsJSON", .text)
                t.column("elapsedSeconds", .double)
                t.column("providerID", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_askThread_scope_updated
                    ON askThread(scopeKey, updatedAt DESC);
                CREATE INDEX IF NOT EXISTS idx_askThread_updated
                    ON askThread(updatedAt DESC);
                CREATE INDEX IF NOT EXISTS idx_askMessage_thread_created
                    ON askMessage(threadID, createdAt ASC);
                """)
        }
        migrator.registerMigration("v13-search-keys") { db in
            // FTS5's UNINDEXED IDs require a full scan on every delete. Keep a
            // stable integer key for each document, including the existing ones.
            // Source tables have text PKs, so their implicit rowids can change.
            try db.execute(sql: """
                CREATE INDEX idx_segment_meeting_start ON transcriptSegment(meetingID, startSeconds);
                CREATE TABLE meetingSearchKey(docID INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE);
                INSERT INTO meetingSearchKey SELECT rowid, meetingID FROM meeting_fts;
                CREATE TABLE segmentSearchKey(docID INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE);
                INSERT INTO segmentSearchKey SELECT rowid, segmentID FROM segment_fts;

                DROP TRIGGER meeting_fts_ai;
                DROP TRIGGER meeting_fts_au;
                DROP TRIGGER meeting_fts_ad;
                CREATE TRIGGER meeting_fts_ai AFTER INSERT ON meeting BEGIN
                    INSERT INTO meetingSearchKey(id) VALUES (new.id);
                    INSERT INTO meeting_fts(rowid, meetingID, title, summary, notesMarkdown, enhancedNotesMarkdown)
                    VALUES (last_insert_rowid(), new.id, new.title, COALESCE(new.summary, ''),
                            new.notesMarkdown, COALESCE(new.enhancedNotesMarkdown, ''));
                END;
                CREATE TRIGGER meeting_fts_au AFTER UPDATE ON meeting
                WHEN new.title IS NOT old.title OR new.summary IS NOT old.summary
                    OR new.notesMarkdown IS NOT old.notesMarkdown
                    OR new.enhancedNotesMarkdown IS NOT old.enhancedNotesMarkdown OR new.id IS NOT old.id
                BEGIN
                    UPDATE meeting_fts SET meetingID = new.id, title = new.title,
                        summary = COALESCE(new.summary, ''), notesMarkdown = new.notesMarkdown,
                        enhancedNotesMarkdown = COALESCE(new.enhancedNotesMarkdown, '')
                    WHERE rowid = (SELECT docID FROM meetingSearchKey WHERE id = old.id);
                    UPDATE meetingSearchKey SET id = new.id WHERE id = old.id AND new.id IS NOT old.id;
                END;
                CREATE TRIGGER meeting_fts_ad AFTER DELETE ON meeting BEGIN
                    DELETE FROM meeting_fts WHERE rowid = (SELECT docID FROM meetingSearchKey WHERE id = old.id);
                    DELETE FROM meetingSearchKey WHERE id = old.id;
                END;

                DROP TRIGGER segment_fts_ai;
                DROP TRIGGER segment_fts_au;
                DROP TRIGGER segment_fts_ad;
                CREATE TRIGGER segment_fts_ai AFTER INSERT ON transcriptSegment BEGIN
                    INSERT INTO segmentSearchKey(id) VALUES (new.id);
                    INSERT INTO segment_fts(rowid, segmentID, meetingID, text, startSeconds)
                    VALUES (last_insert_rowid(), new.id, new.meetingID, new.text, new.startSeconds);
                END;
                CREATE TRIGGER segment_fts_au AFTER UPDATE OF id, meetingID, text, startSeconds ON transcriptSegment
                WHEN new.text IS NOT old.text OR new.startSeconds IS NOT old.startSeconds
                    OR new.meetingID IS NOT old.meetingID OR new.id IS NOT old.id
                BEGIN
                    UPDATE segment_fts SET segmentID = new.id, meetingID = new.meetingID,
                        text = new.text, startSeconds = new.startSeconds
                    WHERE rowid = (SELECT docID FROM segmentSearchKey WHERE id = old.id);
                    UPDATE segmentSearchKey SET id = new.id WHERE id = old.id AND new.id IS NOT old.id;
                END;
                -- The source FK cascades meeting deletions through this same path.
                CREATE TRIGGER segment_fts_ad AFTER DELETE ON transcriptSegment BEGIN
                    DELETE FROM segment_fts WHERE rowid = (SELECT docID FROM segmentSearchKey WHERE id = old.id);
                    DELETE FROM segmentSearchKey WHERE id = old.id;
                END;
                """)
        }
        migrator.registerMigration("v14-personal-tasks") { db in
            try db.create(table: "personalTask") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("content", .text).notNull()
            }
        }
        migrator.registerMigration("v15-note-workspace") { db in
            try db.create(table: "noteInfo") { t in
                t.primaryKey("id", .text).references("meeting", onDelete: .cascade)
                t.column("pinned", .boolean).notNull()
                t.column("archived", .boolean).notNull()
                t.column("tags", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "noteLink") { t in
                t.column("noteID", .text).notNull().references("meeting", onDelete: .cascade)
                t.column("meetingID", .text).notNull().indexed().references("meeting", onDelete: .cascade)
                t.primaryKey(["noteID", "meetingID"])
                t.check(sql: "noteID <> meetingID")
            }
            try db.create(table: "noteVersion") { t in
                t.primaryKey("id", .text)
                t.column("noteID", .text).notNull().indexed().references("meeting", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("markdown", .text).notNull()
                t.column("savedAt", .datetime).notNull()
            }
            try db.alter(table: "personalTask") { t in
                t.add(column: "folderID", .text).references("folder", onDelete: .setNull)
            }
        }
        migrator.registerMigration("v16-meeting-organizer") { db in
            try db.create(table: "organizerState") { t in
                t.primaryKey("meetingID", .text).references("meeting", onDelete: .cascade)
                t.column("payload", .text).notNull()
            }
        }
        return migrator
    }
}

extension AppDatabase {
    func insertClipboardItem(_ item: ClipboardItem) throws {
        try writer.write { db in try item.insert(db) }
    }

    func latestClipboardItem() throws -> ClipboardItem? {
        try writer.read { db in
            try ClipboardItem.order(Column("createdAt").desc).fetchOne(db)
        }
    }

    func fetchClipboardItems(
        search: String? = nil, type: ClipboardItemType? = nil, limit: Int = 300
    ) throws -> [ClipboardItem] {
        try writer.read { db in
            var request = ClipboardItem.order(Column("createdAt").desc).limit(limit)
            if let type {
                request = request.filter(Column("type") == type.rawValue)
            }
            if let search, !search.isEmpty {
                let escaped = search
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                request = request.filter(
                    sql: "textContent LIKE ? ESCAPE '\\' COLLATE NOCASE",
                    arguments: ["%\(escaped)%"])
            }
            return try request.fetchAll(db)
        }
    }

    @discardableResult
    func deleteClipboardItem(id: String) throws -> String? {
        try writer.write { db in
            let path = try ClipboardItem.fetchOne(db, key: id)?.imagePath
            try ClipboardItem.deleteOne(db, key: id)
            return path
        }
    }

    func clearClipboardItems() throws -> [String] {
        try writer.write { db in
            let paths = try String.fetchAll(
                db,
                sql: "SELECT imagePath FROM clipboardItem WHERE imagePath IS NOT NULL")
            try ClipboardItem.deleteAll(db)
            return paths
        }
    }

    func pruneClipboardItems(keep: Int = 500) throws -> [String] {
        let safeKeep = max(0, keep)
        return try writer.write { db in
            let paths = try String.fetchAll(
                db,
                sql: """
                    SELECT imagePath FROM clipboardItem
                    WHERE imagePath IS NOT NULL
                      AND id IN (
                          SELECT id FROM clipboardItem
                          ORDER BY createdAt DESC, id DESC
                          LIMIT -1 OFFSET ?
                      )
                    """,
                arguments: [safeKeep])
            try db.execute(
                sql: """
                    DELETE FROM clipboardItem
                    WHERE id IN (
                        SELECT id FROM clipboardItem
                        ORDER BY createdAt DESC, id DESC
                        LIMIT -1 OFFSET ?
                    )
                    """,
                arguments: [safeKeep])
            return paths
        }
    }
}

extension AppDatabase {
    func insertDictationEntry(_ entry: DictationEntry) throws {
        try writer.write { db in try entry.insert(db) }
    }

    func insertAndPruneDictationEntry(_ entry: DictationEntry, keep: Int = 2000) throws {
        let safeKeep = max(0, keep)
        try writer.write { db in
            try entry.insert(db)
            try db.execute(
                sql: """
                    DELETE FROM dictationEntry
                    WHERE id IN (
                        SELECT id FROM dictationEntry
                        ORDER BY createdAt DESC, id DESC
                        LIMIT -1 OFFSET ?
                    )
                    """,
                arguments: [safeKeep])
        }
    }

    private func filteredDictationRequest(
        since: Date?,
        sourceApp: String?,
        search: String?
    ) -> QueryInterfaceRequest<DictationEntry> {
        var request = DictationEntry.all()
        if let since {
            request = request.filter(Column("createdAt") >= since)
        }
        if let sourceApp, !sourceApp.isEmpty {
            request = request.filter(Column("sourceApp") == sourceApp)
        }
        if let search, !search.isEmpty {
            let escaped = search
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            request = request.filter(
                sql: "text LIKE ? ESCAPE '\\' COLLATE NOCASE",
                arguments: ["%\(escaped)%"])
        }
        return request
    }

    func fetchDictationEntries(
        search: String? = nil,
        since: Date? = nil,
        sourceApp: String? = nil,
        limit: Int = 500,
        offset: Int = 0
    ) throws -> [DictationEntry] {
        try writer.read { db in
            try filteredDictationRequest(since: since, sourceApp: sourceApp, search: search)
                .order(Column("createdAt").desc)
                .limit(limit, offset: offset)
                .fetchAll(db)
        }
    }

    /// Page + total + stats + app list in ONE read transaction, so a save that
    /// lands mid-fetch cannot split the page from its count. Paging past the
    /// first page is keyset (`createdAt`, `id`): rows inserted or deleted
    /// between pages can neither duplicate nor skip.
    func fetchDictationLibrarySnapshot(
        search: String? = nil,
        since: Date? = nil,
        sourceApp: String? = nil,
        limit: Int,
        before: (createdAt: Date, id: String)? = nil
    ) throws -> DictationLibrarySnapshot {
        try writer.read { db in
            var pageRequest = filteredDictationRequest(
                since: since, sourceApp: sourceApp, search: search
            ).order(Column("createdAt").desc, Column("id").desc)
            if let before {
                pageRequest = pageRequest.filter(
                    sql: "(createdAt, id) < (?, ?)",
                    arguments: [before.createdAt, before.id])
            }
            let apps = try Self.dictationSourceApps(db, since: since)
            return DictationLibrarySnapshot(
                entries: try pageRequest.limit(limit).fetchAll(db),
                total: try filteredDictationRequest(
                    since: since, sourceApp: sourceApp, search: search
                ).fetchCount(db),
                stats: try Self.dictationStats(db, since: since, distinctAppCount: apps.count),
                sourceApps: apps)
        }
    }

    func dictationEntryCount(
        search: String? = nil,
        since: Date? = nil,
        sourceApp: String? = nil
    ) throws -> Int {
        try writer.read { db in
            try filteredDictationRequest(since: since, sourceApp: sourceApp, search: search)
                .fetchCount(db)
        }
    }

    /// Distinct non-nil source apps captured in the window, alphabetical.
    func dictationSourceApps(since: Date? = nil) throws -> [String] {
        try writer.read { db in try Self.dictationSourceApps(db, since: since) }
    }

    private static func dictationSourceApps(
        _ db: Database, since: Date?
    ) throws -> [String] {
        var request = DictationEntry
            .select(Column("sourceApp"))
            .filter(Column("sourceApp") != nil)
            .distinct()
            .order(Column("sourceApp"))
        if let since {
            request = request.filter(Column("createdAt") >= since)
        }
        return try String.fetchAll(db, request)
    }

    func dictationStats(since: Date? = nil) throws -> DictationStats {
        try writer.read { db in try Self.dictationStats(db, since: since) }
    }

    private static func dictationStats(
        _ db: Database, since: Date?, distinctAppCount: Int? = nil
    ) throws -> DictationStats {
        var sql: String
        if distinctAppCount != nil {
            sql = """
                SELECT COALESCE(SUM(wordCount), 0) AS words,
                       COALESCE(SUM(durationSeconds), 0) AS duration
                FROM dictationEntry
                """
        } else {
            sql = """
                SELECT COALESCE(SUM(wordCount), 0) AS words,
                       COALESCE(SUM(durationSeconds), 0) AS duration,
                       COUNT(DISTINCT sourceApp) AS apps
                FROM dictationEntry
                """
        }
        if since != nil {
            sql += " WHERE createdAt >= ?"
        }
        let row: Row?
        if let since {
            row = try Row.fetchOne(db, sql: sql, arguments: [since])
        } else {
            row = try Row.fetchOne(db, sql: sql)
        }
        let apps = distinctAppCount ?? Int(row?["apps"] as Int64? ?? 0)
        return DictationStats(
            words: Int(row?["words"] as Int64? ?? 0),
            durationSeconds: row?["duration"] ?? 0,
            apps: apps)
    }

    func deleteDictationEntry(id: String) throws {
        _ = try writer.write { db in try DictationEntry.deleteOne(db, key: id) }
    }
}

extension AppDatabase {
    func fetchFolders() throws -> [Folder] {
        try writer.read { db in
            try Folder.order(Column("team"), Column("position"), Column("name")).fetchAll(db)
        }
    }

    func save(_ folder: Folder) throws {
        try writer.write { db in try folder.save(db) }
    }

    func deleteFolder(id: String) throws {
        _ = try writer.write { db in try Folder.deleteOne(db, key: id) }
    }

    func folderMeetingCounts() throws -> [String: Int] {
        try writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT folderID, COUNT(*) AS count FROM meeting
                    WHERE folderID IS NOT NULL GROUP BY folderID
                    """)
            return Dictionary(
                uniqueKeysWithValues: rows.map { ($0["folderID"] as String, $0["count"] as Int) })
        }
    }
}

extension AppDatabase {
    func fetchWebhooks() throws -> [Webhook] {
        try writer.read { db in try Webhook.order(Column("url")).fetchAll(db) }
    }

    func save(_ webhook: Webhook) throws {
        try writer.write { db in try webhook.save(db) }
    }

    func deleteWebhook(id: String) throws {
        _ = try writer.write { db in try Webhook.deleteOne(db, key: id) }
    }

    func hasEnabledWebhook(for event: WebhookEvent) throws -> Bool {
        try writer.read { db in
            let webhooks = try Webhook.filter(Column("enabled") == true).fetchAll(db)
            return webhooks.contains { $0.subscribes(to: event) }
        }
    }

    func enqueueDeliveries(event: WebhookEvent, payload: String) throws {
        try writer.write { db in
            let webhooks = try Webhook.filter(Column("enabled") == true).fetchAll(db)
            for webhook in webhooks where webhook.subscribes(to: event) {
                try WebhookDelivery.new(webhookID: webhook.id, event: event, payload: payload)
                    .insert(db)
            }
        }
    }

    func dueDeliveries(now: Date = .now, limit: Int = 20) throws -> [(WebhookDelivery, Webhook)] {
        try writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT
                        d.id AS d_id, d.webhookID AS d_webhookID, d.event AS d_event,
                        d.payload AS d_payload, d.attempts AS d_attempts,
                        d.nextAttemptAt AS d_nextAttemptAt, d.status AS d_status,
                        w.id AS w_id, w.url AS w_url, w.secret AS w_secret,
                        w.events AS w_events, w.enabled AS w_enabled
                    FROM webhookDelivery d
                    INNER JOIN webhook w ON w.id = d.webhookID
                    WHERE d.status = 'pending'
                      AND d.nextAttemptAt <= ?
                      AND w.enabled = 1
                    ORDER BY d.nextAttemptAt ASC
                    LIMIT ?
                    """,
                arguments: [now, limit])
            return rows.map { row in
                let delivery = WebhookDelivery(
                    id: row["d_id"],
                    webhookID: row["d_webhookID"],
                    event: row["d_event"],
                    payload: row["d_payload"],
                    attempts: row["d_attempts"],
                    nextAttemptAt: row["d_nextAttemptAt"],
                    status: row["d_status"])
                let webhook = Webhook(
                    id: row["w_id"],
                    url: row["w_url"],
                    secret: row["w_secret"],
                    events: row["w_events"],
                    enabled: row["w_enabled"])
                return (delivery, webhook)
            }
        }
    }

    func nextPendingDeliveryDate() throws -> Date? {
        try writer.read { db in
            try Date.fetchOne(
                db,
                sql: """
                    SELECT MIN(d.nextAttemptAt)
                    FROM webhookDelivery d
                    INNER JOIN webhook w ON w.id = d.webhookID
                    WHERE d.status = 'pending' AND w.enabled = 1
                    """)
        }
    }

    func pruneCompletedDeliveries(keepRecent: Int = 200) throws {
        let safeKeep = max(0, keepRecent)
        try writer.write { db in
            try db.execute(
                sql: """
                    DELETE FROM webhookDelivery
                    WHERE status != 'pending'
                      AND id NOT IN (
                          SELECT id FROM webhookDelivery
                          WHERE status != 'pending'
                          ORDER BY nextAttemptAt DESC
                          LIMIT ?
                      )
                    """,
                arguments: [safeKeep])
        }
    }

    func updateDelivery(_ delivery: WebhookDelivery) throws {
        try writer.write { db in try delivery.save(db) }
    }

    func fetchTemplates() throws -> [MeetingTemplate] {
        try writer.read { db in
            try MeetingTemplate.order(Column("isBuiltin").desc, Column("name")).fetchAll(db)
        }
    }

    func fetchTemplate(id: String) throws -> MeetingTemplate? {
        try writer.read { db in try MeetingTemplate.fetchOne(db, key: id) }
    }

    func save(_ template: MeetingTemplate) throws {
        try writer.write { db in try template.save(db) }
    }

    func deleteTemplate(id: String) throws {
        _ = try writer.write { db in try MeetingTemplate.deleteOne(db, key: id) }
    }
}

extension AppDatabase {
    func fetchPersonalTasks() throws -> [PersonalTask] {
        try writer.read { try PersonalTask.order(Column("createdAt").desc).fetchAll($0) }
    }

    func save(_ task: PersonalTask, confirmation: OrganizerConfirmation? = nil) throws {
        try writer.write { db in
            try confirmation?.persist(in: db)
            try task.save(db)
        }
    }

    func editTasks(meetingID: String, confirmation: OrganizerConfirmation? = nil,
                   edit: ([PlannedTask]) throws -> [PlannedTask]) throws -> Meeting {
        try writer.write { db in
            try confirmation?.persist(in: db)
            guard var meeting = try Meeting.fetchOne(db, key: meetingID) else { throw TaskEditError.changed }
            let old = try PlannedTask.read(meeting.actionItemsJSON)
            let tasks = try edit(old)
            if tasks != old {
                meeting.actionItemsJSON = try PlannedTask.encode(tasks)
                try meeting.update(db, columns: ["actionItemsJSON"])
            }
            return meeting
        }
    }

    /// Replaces tasks from any number of sources, all of them or none.
    func replaceTasks(_ changes: [TaskChange], personal: [PersonalTask]) throws -> [Meeting] {
        var byMeeting: [String: [(index: Int, change: TaskChange)]] = [:]
        for change in changes {
            if case .meeting(let id, let index) = change.id { byMeeting[id, default: []].append((index, change)) }
        }
        return try writer.write { db in
            for task in personal { try task.update(db) }
            return try byMeeting.map { id, edits in
                guard var meeting = try Meeting.fetchOne(db, key: id) else { throw TaskEditError.changed }
                var tasks = try PlannedTask.read(meeting.actionItemsJSON)
                for (index, change) in edits {
                    guard tasks.indices.contains(index), tasks[index] == change.old else { throw TaskEditError.changed }
                    tasks[index] = change.new
                }
                meeting.actionItemsJSON = try PlannedTask.encode(tasks)
                try meeting.update(db, columns: ["actionItemsJSON"])
                return meeting
            }
        }
    }

    func fetchMeetings(folderID: String? = nil, limit: Int? = nil) throws -> [Meeting] {
        try writer.read { db in
            var request = Meeting.order(Column("createdAt").desc)
            if let folderID { request = request.filter(Column("folderID") == folderID) }
            if let limit { request = request.limit(max(0, limit)) }
            return try request.fetchAll(db)
        }
    }

    func fetchMeeting(id: String) throws -> Meeting? {
        try writer.read { db in try Meeting.fetchOne(db, key: id) }
    }

    /// Builds an FTS5 prefix-AND query (`"foo"* AND "bar"*`) for ordinary text
    /// queries. Returns `nil` when the query contains literal symbols (such as
    /// `%`, `+`, `/`, `.`) so callers fall back to exact `LIKE ESCAPE '\\'`.
    static func ftsQuery(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for scalar in trimmed.unicodeScalars {
            let ok =
                CharacterSet.alphanumerics.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar == "-" || scalar == "'" || scalar == "\u{2019}"
            if !ok { return nil }
        }
        let tokens = trimmed.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
            .joined(separator: " AND ")
    }

    func searchMeetings(query: String) throws -> [Meeting] {
        try searchMeetingHits(query: query).map(\.meeting)
    }

    /// Ask already has the scoped meetings. Ranking only needs matching IDs,
    /// without fetching a transcript snippet or large note fields for every hit.
    func matchingMeetingIDs(keyword: String) throws -> [String] {
        guard let query = Self.ftsQuery(for: keyword) else { return [] }
        return try writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM meeting WHERE id IN (
                    SELECT meetingID FROM meeting_fts WHERE meeting_fts MATCH :q
                    UNION ALL
                    SELECT meetingID FROM segment_fts WHERE segment_fts MATCH :q
                ) ORDER BY createdAt DESC
                """, arguments: ["q": query])
        }
    }

    func searchMeetingHits(query: String) throws -> [MeetingSearchHit] {
        try writer.read { try Self.searchMeetingHits(in: $0, query: query) }
    }

    /// The async reader interrupts SQLite when the user types a new query.
    func searchMeetingHits(query: String) async throws -> [MeetingSearchHit] {
        try await writer.read { try Self.searchMeetingHits(in: $0, query: query) }
    }

    private static func searchMeetingHits(in db: Database, query: String) throws -> [MeetingSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let sql: String
        let term: String
        if let fts = ftsQuery(for: trimmed) {
            term = fts
            // SQLite takes segmentID from the row supplying the single MIN.
            // A title-only match has NULL time and loses to any transcript hit.
            sql = """
                WITH matches AS (
                    SELECT meetingID, NULL AS segmentID, NULL AS startSeconds
                    FROM meeting_fts WHERE meeting_fts MATCH :q
                    UNION ALL
                    SELECT meetingID, segmentID, startSeconds
                    FROM segment_fts WHERE segment_fts MATCH :q
                ), earliest AS (
                    SELECT meetingID, segmentID, MIN(startSeconds) FROM matches GROUP BY meetingID
                )
                SELECT m.*, s.id AS hitID, s.text, s.startSeconds, s.speaker
                FROM earliest e JOIN meeting m ON m.id = e.meetingID
                LEFT JOIN transcriptSegment s ON s.id = e.segmentID
                ORDER BY m.createdAt DESC
                """
        } else {
            let escaped = trimmed
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            term = "%\(escaped)%"
            sql = """
                SELECT m.*, s.id AS hitID, s.text, s.startSeconds, s.speaker
                FROM meeting m LEFT JOIN transcriptSegment s ON s.rowid = (
                    SELECT rowid FROM transcriptSegment
                    WHERE meetingID = m.id AND text LIKE :q ESCAPE '\\' COLLATE NOCASE
                    ORDER BY startSeconds LIMIT 1
                )
                WHERE s.id IS NOT NULL OR m.title LIKE :q ESCAPE '\\' COLLATE NOCASE
                   OR m.notesMarkdown LIKE :q ESCAPE '\\' COLLATE NOCASE
                   OR m.enhancedNotesMarkdown LIKE :q ESCAPE '\\' COLLATE NOCASE
                   OR m.summary LIKE :q ESCAPE '\\' COLLATE NOCASE
                ORDER BY m.createdAt DESC
                """
        }
        let rows = try Row.fetchCursor(db, sql: sql, arguments: ["q": term])
        var hits: [MeetingSearchHit] = []
        while let row = try rows.next() {
            hits.append(MeetingSearchHit(
                meeting: try Meeting(row: row), matchedSegmentID: row["hitID"],
                matchedSnippet: row["text"], matchedStartSeconds: row["startSeconds"],
                matchedSpeaker: row["speaker"]))
        }
        return hits
    }

    func meetingIDsWithFinalSegments() throws -> Set<String> {
        try writer.read { db in
            let ids = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM meeting WHERE EXISTS (
                        SELECT 1 FROM transcriptSegment WHERE meetingID = meeting.id AND isFinal = 1
                    )
                    """)
            return Set(ids)
        }
    }

    func save(_ meeting: Meeting, noteInfo: NoteInfo? = nil, organization: OrganizerState? = nil) throws {
        try writer.write { db in
            try meeting.save(db)
            try noteInfo?.save(db)
            try organization?.save(db)
        }
    }

    func deleteMeeting(id: String) throws {
        _ = try writer.write { db in try Meeting.deleteOne(db, key: id) }
    }

    func segmentIDs(meetingID: String) throws -> Set<String> {
        try writer.read { db in
            try String.fetchSet(db, sql: "SELECT id FROM transcriptSegment WHERE meetingID = ?",
                                arguments: [meetingID])
        }
    }

    /// Text-only consumers never need to decode the recognizer's per-word JSON.
    /// Keep word timings for playback and every path that writes segments back.
    func transcriptPage(meetingID: String, limit: Int, offset: Int) throws -> (total: Int, rows: [TranscriptSegment]) {
        try writer.read { db in
            let rows = TranscriptSegment.filter(Column("meetingID") == meetingID && Column("isFinal") == true)
            let page = rows.select(sql: "id, meetingID, channel, speaker, text, startSeconds, endSeconds, isFinal")
                .order(Column("startSeconds"), Column("id")).limit(limit, offset: offset)
            return try (rows.fetchCount(db), page.fetchAll(db))
        }
    }

    func fetchSegments(
        meetingID: String, finalOnly: Bool = false, includeWords: Bool = true
    ) throws -> [TranscriptSegment] {
        try writer.read { db in
            var request = TranscriptSegment
                .filter(Column("meetingID") == meetingID)
                .order(Column("startSeconds"))
            if !includeWords {
                request = request.select(sql: "id, meetingID, channel, speaker, text, startSeconds, endSeconds, isFinal")
            }
            if finalOnly {
                request = request.filter(Column("isFinal") == true)
            }
            return try request.fetchAll(db)
        }
    }

    func save(_ segment: TranscriptSegment) throws {
        try writer.write { db in try segment.save(db) }
    }

    func saveSegments(_ segments: [TranscriptSegment]) throws {
        guard !segments.isEmpty else { return }
        try writer.write { db in
            for segment in segments {
                try segment.save(db)
            }
        }
    }

    func renameSpeaker(meetingID: String, from oldName: String, to newName: String) throws {
        _ = try renameSpeakerAndEnrollVoiceprint(
            meetingID: meetingID, from: oldName, to: newName, enroll: false)
    }

    /// Renames every matching segment in `meetingID`, re-keys its cached speaker
    /// embedding if one exists, and optionally enrolls/merges the embedding into
    /// persistent `speakerVoiceprint` storage. Returns `true` when a voiceprint was saved.
    /// With `onlyLineID`, only that line changes, and no voice is touched.
    @discardableResult
    func renameSpeakerAndEnrollVoiceprint(
        meetingID: String,
        from oldName: String,
        to newName: String,
        onlyLineID: String? = nil,
        enroll: Bool = true
    ) throws -> Bool {
        try writer.write { db in
            if let onlyLineID {
                try db.execute(
                    sql: "UPDATE transcriptSegment SET speaker = ? WHERE id = ? AND meetingID = ? AND speaker = ?",
                    arguments: [newName, onlyLineID, meetingID, oldName])
                return false
            }
            try db.execute(
                sql: "UPDATE transcriptSegment SET speaker = ? WHERE meetingID = ? AND speaker = ?",
                arguments: [newName, meetingID, oldName])

            guard let existing = try MeetingSpeakerEmbedding.fetchOne(
                db,
                sql: "SELECT * FROM meetingSpeakerEmbedding WHERE meetingID = ? AND speakerLabel = ?",
                arguments: [meetingID, oldName])
            else { return false }

            let vector = VoiceprintMath.decode(existing.embedding)
            try db.execute(
                sql: "DELETE FROM meetingSpeakerEmbedding WHERE meetingID = ? AND speakerLabel = ?",
                arguments: [meetingID, oldName])

            try Self.addMeetingVoice(in: db, meetingID: meetingID, label: newName, vector: vector)

            guard enroll, VoiceprintMath.isEnrollableName(newName), !vector.isEmpty else {
                return false
            }
            try Self.upsertVoiceprint(in: db, name: newName, vector: vector)
            return true
        }
    }

    func fetchVoiceprints() throws -> [SpeakerVoiceprint] {
        try writer.read { db in
            try SpeakerVoiceprint.fetchAll(
                db,
                sql: "SELECT * FROM speakerVoiceprint ORDER BY name COLLATE NOCASE ASC")
        }
    }

    func enrollVoiceprint(name: String, vector: [Float]) throws {
        guard VoiceprintMath.isEnrollableName(name) else { return }
        let normalized = VoiceprintMath.normalized(vector)
        guard !normalized.isEmpty else { return }
        try writer.write { db in
            try Self.upsertVoiceprint(in: db, name: name, vector: normalized)
        }
    }

    func deleteVoiceprint(id: String) throws {
        _ = try writer.write { db in try SpeakerVoiceprint.deleteOne(db, key: id) }
    }

    /// Adds the voices of the recording just heard. Those of an earlier one
    /// stay while they have lines in the transcript: a meeting transcribed
    /// again has none left, a resumed one still does.
    func saveMeetingSpeakerEmbeddings(meetingID: String, embeddings: [String: [Float]]) throws {
        try writer.write { db in
            try db.execute(
                sql: """
                    DELETE FROM meetingSpeakerEmbedding WHERE meetingID = ? AND speakerLabel NOT IN (
                        SELECT speaker FROM transcriptSegment WHERE meetingID = ?
                    )
                    """,
                arguments: [meetingID, meetingID])
            for (label, vector) in embeddings {
                try Self.addMeetingVoice(in: db, meetingID: meetingID, label: label, vector: vector)
            }
        }
    }

    /// The same person heard twice in a meeting is one voice.
    private static func addMeetingVoice(
        in db: Database, meetingID: String, label: String, vector: [Float]
    ) throws {
        let known = try MeetingSpeakerEmbedding.fetchOne(
            db,
            sql: "SELECT * FROM meetingSpeakerEmbedding WHERE meetingID = ? AND speakerLabel = ?",
            arguments: [meetingID, label])
        let merged = VoiceprintMath.merge(
            existing: known.map { VoiceprintMath.decode($0.embedding) } ?? [], sampleCount: 1, incoming: vector)
        guard !merged.isEmpty else { return }
        try MeetingSpeakerEmbedding(
            meetingID: meetingID, speakerLabel: label, embedding: VoiceprintMath.encode(merged)
        ).save(db)
    }

    private static func upsertVoiceprint(in db: Database, name: String, vector: [Float]) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = VoiceprintMath.normalized(vector)
        guard !trimmed.isEmpty, !norm.isEmpty else { return }
        if var existing = try SpeakerVoiceprint.fetchOne(
            db,
            sql: "SELECT * FROM speakerVoiceprint WHERE LOWER(name) = LOWER(?) LIMIT 1",
            arguments: [trimmed])
        {
            let merged = VoiceprintMath.merge(
                existing: existing.vector,
                sampleCount: existing.sampleCount,
                incoming: norm)
            existing.name = trimmed
            existing.embedding = VoiceprintMath.encode(merged)
            existing.sampleCount += 1
            existing.updatedAt = .now
            try existing.update(db)
        } else {
            let record = SpeakerVoiceprint(
                id: UUID().uuidString,
                name: trimmed,
                embedding: VoiceprintMath.encode(norm),
                sampleCount: 1,
                updatedAt: .now)
            try record.insert(db)
        }
    }

    // MARK: - Ask conversation history (v12)

    func fetchAskThreads(scopeKey: String? = nil, limit: Int = 60) throws -> [AskThread] {
        try writer.read { db in
            if let scopeKey {
                return try AskThread.fetchAll(
                    db,
                    sql: "SELECT * FROM askThread WHERE scopeKey = ? ORDER BY updatedAt DESC LIMIT ?",
                    arguments: [scopeKey, limit])
            }
            return try AskThread.fetchAll(
                db,
                sql: "SELECT * FROM askThread ORDER BY updatedAt DESC LIMIT ?",
                arguments: [limit])
        }
    }

    func fetchLibraryAskThreads(limit: Int = 60) throws -> [AskThread] {
        try writer.read { db in
            try AskThread.fetchAll(
                db,
                sql: "SELECT * FROM askThread WHERE meetingID IS NULL ORDER BY updatedAt DESC LIMIT ?",
                arguments: [limit])
        }
    }

    func fetchAskMessages(threadID: String) throws -> [AskMessageRecord] {
        try writer.read { db in
            try AskMessageRecord.fetchAll(
                db,
                sql: "SELECT * FROM askMessage WHERE threadID = ? ORDER BY createdAt ASC",
                arguments: [threadID])
        }
    }

    /// What was asked in each conversation, in order and in full: a thread's
    /// title only keeps the first 80 characters of its first question.
    func fetchAskQuestions(threadIDs: [String]) throws -> [String: [String]] {
        try writer.read { db in
            let rows = try AskMessageRecord
                .filter(threadIDs.contains(Column("threadID")))
                .order(Column("createdAt"))
                .select(Column("threadID"), Column("question"), as: Row.self)
                .fetchAll(db)
            return Dictionary(grouping: rows) { $0["threadID"] as String }
                .mapValues { $0.map { $0["question"] as String } }
        }
    }

    func askMessageCount(forMeetingID meetingID: String) throws -> Int {
        try writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM askMessage
                    INNER JOIN askThread ON askThread.id = askMessage.threadID
                    WHERE askThread.meetingID = ?
                    """,
                arguments: [meetingID]) ?? 0
        }
    }

    @discardableResult
    func saveAskExchange(
        threadID: String,
        scopeKey: String,
        meetingID: String?,
        scopeTitle: String,
        exchange: AskExchange,
        providerID: String
    ) throws -> AskThread {
        let now = Date.now
        let citationsJSON: String? = exchange.citations.isEmpty
            ? nil
            : (try? JSONEncoder().encode(exchange.citations)).flatMap { String(data: $0, encoding: .utf8) }
        return try writer.write { db in
            var thread: AskThread
            if var existing = try AskThread.fetchOne(db, key: threadID) {
                existing.updatedAt = now
                try existing.update(db)
                thread = existing
            } else {
                let rawTitle = exchange.question.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.count > 80 ? String(rawTitle.prefix(80)) + "…" : rawTitle
                thread = AskThread(
                    id: threadID,
                    scopeKey: scopeKey,
                    meetingID: meetingID,
                    title: title.isEmpty ? "Conversation" : title,
                    scopeTitle: scopeTitle,
                    createdAt: now,
                    updatedAt: now)
                try thread.insert(db)
            }
            let message = AskMessageRecord(
                id: exchange.id,
                threadID: threadID,
                question: exchange.question,
                answer: exchange.answer,
                citationsJSON: citationsJSON,
                elapsedSeconds: exchange.elapsedSeconds,
                providerID: providerID,
                createdAt: now)
            try message.save(db)
            return thread
        }
    }

    func deleteAskThread(id: String) throws {
        _ = try writer.write { db in try AskThread.deleteOne(db, key: id) }
    }

    /// Replaces a channel's transcript, except the lines in `keeping`: an
    /// earlier recording's, whose audio is gone, cannot be transcribed again.
    func replaceSegments(
        meetingID: String, channel: AudioChannel, with segments: [TranscriptSegment],
        keeping: Set<String> = []
    ) throws {
        try writer.write { db in
            try TranscriptSegment
                .filter(Column("meetingID") == meetingID)
                .filter(Column("channel") == channel.rawValue)
                .filter(!keeping.contains(Column("id")))
                .deleteAll(db)
            for segment in segments {
                try segment.insert(db)
            }
        }
    }

    /// Replaces exactly the given segments, so rows saved after the caller
    /// fetched them (e.g. a recording that started meanwhile) survive. Does
    /// nothing and returns false when any of them was deleted or edited since
    /// (another rewrite, a speaker rename): a stale snapshot written back
    /// would duplicate or revert those rows.
    @discardableResult
    func replaceSegments(
        _ originals: [TranscriptSegment], with segments: [TranscriptSegment]
    ) throws -> Bool {
        try writer.write { db in
            let current = try TranscriptSegment.fetchAll(db, keys: originals.map(\.id))
            guard Set(current) == Set(originals), current.count == originals.count else {
                return false
            }
            _ = try TranscriptSegment.deleteAll(db, keys: originals.map(\.id))
            for segment in segments {
                try segment.save(db)
            }
            return true
        }
    }
}
