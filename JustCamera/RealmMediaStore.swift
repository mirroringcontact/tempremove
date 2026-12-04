import Foundation
import RealmSwift
import CryptoKit
import Security
import UniformTypeIdentifiers

final class MediaRecord: Object {
    @Persisted(primaryKey: true) var id: String
    @Persisted(indexed: true) var account: String
    @Persisted var legacyName: String
    @Persisted var fileExtension: String
    @Persisted var isVideo: Bool
    @Persisted var addedAt: Date
    @Persisted var byteSize: Int
    @Persisted var complete: Bool
}

final class MediaChunk: Object {
    @Persisted(primaryKey: true) var id: String
    @Persisted(indexed: true) var mediaID: String
    @Persisted var index: Int
    @Persisted var sealed: Data
}

struct StoredMedia: Sendable {
    let id: String
    let fileExtension: String
    let isVideo: Bool
    let addedAt: Date
    let byteSize: Int
}

/// Media bytes live in Realm as AES-GCM sealed chunks.
///
/// Each Realm file is opened on a short-lived thread and released before the
/// next one is touched. Realm caches mappings per-thread, so opening several
/// shards on the same thread (or deleting gigabytes of chunks in one write)
/// exhausts the process address space (`std::bad_alloc` / `mmap failed`).
enum RealmMediaStore {
    private static let chunkSize = 512 * 1024
    private static let chunksPerTransaction = 16
    fileprivate static let shardPhysicalLimit: Int64 = 600 * 1024 * 1024
    /// Retired files larger than this are never opened: mapping them is what
    /// originally crashed the library.
    private static let recoverableShardLimit: Int64 = 700 * 1024 * 1024
    private static let storeLock = NSRecursiveLock()

    // MARK: - Isolated Realm access

    private static func configuration(fileURL: URL) -> Realm.Configuration {
        Realm.Configuration(fileURL: fileURL,
                            schemaVersion: 1,
                            objectTypes: [MediaRecord.self, MediaChunk.self])
    }

    /// Opens `url` on a brand-new thread so Realm's per-thread cache dies with
    /// it and the file mapping is released. Objective-C exceptions become
    /// Swift errors instead of terminating the app.
    @discardableResult
    private static func withRealm<T>(at url: URL, _ body: @escaping (Realm) throws -> T) throws -> T {
        let box = ThreadBox<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            autoreleasepool {
                var outcome: Result<T, Error> = .failure(CocoaError(.fileReadUnknown))
                let exception = ExceptionCatcher.catching {
                    do {
                        let realm = try Realm(configuration: configuration(fileURL: url))
                        outcome = .success(try body(realm))
                    } catch {
                        outcome = .failure(error)
                    }
                }
                if let exception { outcome = .failure(exception) }
                box.result = outcome
                done.signal()
            }
        }
        thread.name = "justcamera.realm." + url.lastPathComponent
        thread.qualityOfService = .userInitiated
        thread.start()
        done.wait()
        return try box.result.get()
    }

    // MARK: - Files

    private static func databaseFolder() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("Database", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen],
                                               ofItemAtPath: folder.path)
        return folder
    }

    private static func retireLegacyShard() {
        guard let folder = try? databaseFolder() else { return }
        let legacy = folder.appendingPathComponent("JustCamera.realm")
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }
        var target = folder.appendingPathComponent("JustCamera-legacy.realm")
        if FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("JustCamera-legacy-extra.realm")
        }
        try? FileManager.default.moveItem(at: legacy, to: target)
    }

    private static func retireBrokenShard(_ url: URL) {
        guard let folder = try? databaseFolder() else { return }
        var target = folder.appendingPathComponent("JustCamera-retired-" + url.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("JustCamera-retired-\(UUID().uuidString)-" + url.lastPathComponent)
        }
        try? FileManager.default.moveItem(at: url, to: target)
    }

    private static func retiredFiles() throws -> [URL] {
        let folder = try databaseFolder()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names
            .filter { ($0.hasPrefix("JustCamera-legacy") || $0.hasPrefix("JustCamera-retired-")) && $0.hasSuffix(".realm") }
            .sorted()
            .map { folder.appendingPathComponent($0) }
    }

    private static func shardFiles() throws -> [URL] {
        let folder = try databaseFolder()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names
            .filter { $0.hasPrefix("JustCamera-shard-") && $0.hasSuffix(".realm") }
            .compactMap { name -> (Int, URL)? in
                let indexPart = name.dropFirst("JustCamera-shard-".count).dropLast(".realm".count)
                guard let index = Int(indexPart) else { return nil }
                return (index, folder.appendingPathComponent(name))
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    private static func nextShardURL() throws -> URL {
        let folder = try databaseFolder()
        let existing = try shardFiles()
        let indices = existing.compactMap {
            Int($0.deletingPathExtension().lastPathComponent.dropFirst("JustCamera-shard-".count))
        }
        return folder.appendingPathComponent("JustCamera-shard-\((indices.max() ?? 0) + 1).realm")
    }

    private static func physicalSize(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private static func newestWritableShard() throws -> URL {
        if let last = try shardFiles().last, physicalSize(of: last) < shardPhysicalLimit {
            return last
        }
        return try nextShardURL()
    }

    private static func locate(_ mediaID: String) -> URL? {
        guard let shards = try? shardFiles() else { return nil }
        for shard in shards {
            do {
                let found: Bool = try withRealm(at: shard) { realm in
                    realm.object(ofType: MediaRecord.self, forPrimaryKey: mediaID)?.complete == true
                }
                if found { return shard }
            } catch {
                retireBrokenShard(shard)
            }
        }
        return nil
    }

    // MARK: - Crypto

    private static func encryptionKey() throws -> SymmetricKey {
        let service = "com.justcamera.media-store"
        let account = "chunk-key"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let found = SecItemCopyMatching(query as CFDictionary, &item)
        if found == errSecSuccess, let data = item as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes.removeValue(forKey: kSecReturnData as String)
        attributes.removeValue(forKey: kSecMatchLimit as String)
        let added = SecItemAdd(attributes as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else {
            throw NSError(domain: "MediaStore", code: Int(added),
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось создать ключ шифрования"])
        }
        return key
    }

    private static func seal(_ plain: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plain, using: encryptionKey()).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        return combined
    }

    private static func open(_ sealed: Data) throws -> Data {
        try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: encryptionKey())
    }

    // MARK: - Ingest

    @discardableResult
    static func ingest(fileAt url: URL, account: String, addedAt: Date) throws -> String {
        storeLock.lock()
        defer { storeLock.unlock() }
        let home = try newestWritableShard()
        let ext = url.pathExtension.lowercased()
        let isVideo = UTType(filenameExtension: ext)?.conforms(to: .movie) == true
        let id = UUID().uuidString
        try withRealm(at: home) { realm in
            let record = MediaRecord()
            record.id = id
            record.account = account
            record.legacyName = url.lastPathComponent
            record.fileExtension = ext
            record.isVideo = isVideo
            record.addedAt = addedAt
            record.complete = false
            try realm.write { realm.add(record) }
        }
        do {
            var writer = ChunkWriter(url: home, estimate: physicalSize(of: home))
            let size = try storeChunks(of: url, mediaID: id, into: &writer)
            try withRealm(at: home) { realm in
                try realm.write {
                    guard let record = realm.object(ofType: MediaRecord.self, forPrimaryKey: id) else { return }
                    record.byteSize = size
                    record.complete = true
                }
            }
        } catch {
            deleteChunks(of: id)
            try? withRealm(at: home) { realm in
                try realm.write {
                    if let stored = realm.object(ofType: MediaRecord.self, forPrimaryKey: id) {
                        realm.delete(stored)
                    }
                }
            }
            throw error
        }
        return id
    }

    static func replaceContents(of mediaID: String, fileAt url: URL) throws {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard let home = locate(mediaID) else { throw CocoaError(.fileNoSuchFile) }
        let ext: String = try withRealm(at: home) { realm in
            guard let record = realm.object(ofType: MediaRecord.self, forPrimaryKey: mediaID) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let ext = record.fileExtension
            try realm.write {
                record.complete = false
                record.byteSize = 0
            }
            return ext
        }
        deleteChunks(of: mediaID)
        var writer = ChunkWriter(url: home, estimate: physicalSize(of: home))
        let size = try storeChunks(of: url, mediaID: mediaID, into: &writer)
        try withRealm(at: home) { realm in
            try realm.write {
                guard let record = realm.object(ofType: MediaRecord.self, forPrimaryKey: mediaID) else { return }
                record.byteSize = size
                record.complete = true
            }
        }
        removeCachedFile(id: mediaID, fileExtension: ext)
    }

    private struct SealedChunk {
        let id: String
        let mediaID: String
        let index: Int
        let sealed: Data
    }

    private struct ChunkWriter {
        var url: URL
        var estimate: Int64

        mutating func write(_ batch: [SealedChunk]) throws {
            guard !batch.isEmpty else { return }
            let batchEstimate = Int64(Double(batch.reduce(0) { $0 + $1.sealed.count }) * 1.5)
            if estimate > 0, estimate + batchEstimate > RealmMediaStore.shardPhysicalLimit {
                url = try RealmMediaStore.nextShardURL()
                estimate = 0
            }
            let target = url
            try RealmMediaStore.withRealm(at: target) { realm in
                try realm.write {
                    for item in batch {
                        let chunk = MediaChunk()
                        chunk.id = item.id
                        chunk.mediaID = item.mediaID
                        chunk.index = item.index
                        chunk.sealed = item.sealed
                        realm.add(chunk, update: .modified)
                    }
                }
            }
            estimate = max(estimate + batchEstimate, RealmMediaStore.physicalSize(of: target))
        }
    }

    private static func storeChunks(of url: URL, mediaID: String, into writer: inout ChunkWriter) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var index = 0
        var total = 0
        var batch: [SealedChunk] = []
        while true {
            var written = 0
            try autoreleasepool {
                let plain = try handle.read(upToCount: chunkSize) ?? Data()
                guard !plain.isEmpty else { return }
                let sealed = try seal(plain)
                batch.append(SealedChunk(id: "\(mediaID)#\(index)", mediaID: mediaID, index: index, sealed: sealed))
                written = plain.count
            }
            if written == 0 { break }
            total += written
            index += 1
            if batch.count >= chunksPerTransaction {
                try writer.write(batch)
                batch = []
            }
        }
        try writer.write(batch)
        return total
    }

    // MARK: - Reading

    static func list(account: String) throws -> [StoredMedia] {
        storeLock.lock()
        defer { storeLock.unlock() }
        retireLegacyShard()
        var result: [StoredMedia] = []
        for shard in try shardFiles() {
            do {
                let records: [StoredMedia] = try withRealm(at: shard) { realm in
                    realm.objects(MediaRecord.self)
                        .filter("account == %@ AND complete == true", account)
                        .map { StoredMedia(id: $0.id, fileExtension: $0.fileExtension, isVideo: $0.isVideo,
                                           addedAt: $0.addedAt, byteSize: $0.byteSize) }
                }
                result += records
            } catch {
                retireBrokenShard(shard)
            }
        }
        return result.sorted { $0.addedAt > $1.addedAt }
    }

    static func exists(_ mediaID: String) -> Bool {
        storeLock.lock()
        defer { storeLock.unlock() }
        return locate(mediaID) != nil
    }

    static func mediaID(forFileURL url: URL) -> String? {
        let id = url.deletingPathExtension().lastPathComponent
        return exists(id) ? id : nil
    }

    static func materializedURL(for media: StoredMedia) throws -> URL {
        storeLock.lock()
        defer { storeLock.unlock() }
        let folder = try cacheDirectory()
        let url = folder.appendingPathComponent(media.id + "." + (media.fileExtension.isEmpty ? "dat" : media.fileExtension))
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == media.byteSize {
            return url
        }
        var plan: [(shard: URL, firstIndex: Int)] = []
        for shard in try shardFiles() {
            do {
                let first: Int? = try withRealm(at: shard) { realm in
                    realm.objects(MediaChunk.self)
                        .filter("mediaID == %@", media.id)
                        .sorted(byKeyPath: "index")
                        .first?.index
                }
                if let first { plan.append((shard, first)) }
            } catch {
                retireBrokenShard(shard)
            }
        }
        guard !plan.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        plan.sort { $0.firstIndex < $1.firstIndex }
        let temporary = folder.appendingPathComponent(media.id + ".tmp")
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: temporary)
        var written = 0
        do {
            for entry in plan {
                var start = entry.firstIndex
                while true {
                    let sealed: [Data] = try withRealm(at: entry.shard) { realm in
                        Array(realm.objects(MediaChunk.self)
                            .filter("mediaID == %@ AND index >= %@", media.id, start)
                            .sorted(byKeyPath: "index")
                            .prefix(chunksPerTransaction)
                            .map(\.sealed))
                    }
                    if sealed.isEmpty { break }
                    for blob in sealed {
                        let plain = try open(blob)
                        try handle.write(contentsOf: plain)
                        written += plain.count
                    }
                    start += sealed.count
                }
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        guard written == media.byteSize else {
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileReadCorruptFile)
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temporary, to: url)
        return url
    }

    private static func cacheDirectory() throws -> URL {
        let root = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("MediaCache", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func removeCachedFile(id: String, fileExtension: String) {
        guard let folder = try? cacheDirectory() else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id + "." + fileExtension))
    }

    // MARK: - Deletion

    /// Deletes matching chunks in small batches, one shard at a time, so a
    /// leftover multi-gigabyte ingest cannot `bad_alloc` the process.
    private static func deleteChunks(of mediaID: String) {
        guard let shards = try? shardFiles() else { return }
        for shard in shards {
            while true {
                let remaining: Int
                do {
                    remaining = try withRealm(at: shard) { realm in
                        let matches = realm.objects(MediaChunk.self).filter("mediaID == %@", mediaID)
                        let batch = Array(matches.prefix(chunksPerTransaction))
                        guard !batch.isEmpty else { return 0 }
                        try realm.write { realm.delete(batch) }
                        return matches.count - batch.count
                    }
                } catch {
                    retireBrokenShard(shard)
                    break
                }
                if remaining <= 0 { break }
            }
        }
    }

    static func delete(mediaID: String) throws {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard let home = locate(mediaID) else { return }
        let ext: String = (try? withRealm(at: home) { realm in
            guard let record = realm.object(ofType: MediaRecord.self, forPrimaryKey: mediaID) else { return "" }
            let ext = record.fileExtension
            try realm.write { realm.delete(record) }
            return ext
        }) ?? ""
        deleteChunks(of: mediaID)
        removeCachedFile(id: mediaID, fileExtension: ext)
    }

    static func deleteStoredMedia(at url: URL) throws {
        if let id = mediaID(forFileURL: url) {
            try delete(mediaID: id)
        }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Migration of leftover plain files

    /// Moves leftover plaintext files into the encrypted store. Does not open
    /// retired shards and does not bulk-delete incomplete chunks: both of those
    /// previously took the whole library down with `std::bad_alloc`.
    static func migratePlaintext(in folders: [(folder: URL, account: String)]) throws {
        storeLock.lock()
        defer { storeLock.unlock() }
        retireLegacyShard()
        var known = Set<String>()
        for shard in try shardFiles() {
            do {
                let names: [String] = try withRealm(at: shard) { realm in
                    realm.objects(MediaRecord.self).filter("complete == true").map {
                        $0.account + "|" + $0.legacyName
                    }
                }
                known.formUnion(names)
            } catch {
                retireBrokenShard(shard)
            }
        }
        for (folder, account) in folders {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .creationDateKey])
            else { continue }
            for file in files {
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .creationDateKey])
                guard values?.isRegularFile == true,
                      let type = UTType(filenameExtension: file.pathExtension),
                      type.conforms(to: .movie) || type.conforms(to: .image) else { continue }
                if !known.contains(account + "|" + file.lastPathComponent) {
                    let added = values?.contentModificationDate ?? values?.creationDate ?? Date()
                    try ingest(fileAt: file, account: account, addedAt: added)
                    known.insert(account + "|" + file.lastPathComponent)
                }
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Sharing / cache

    static func exportRealmCopies() throws -> [URL] {
        storeLock.lock()
        defer { storeLock.unlock() }
        retireLegacyShard()
        var sources = try shardFiles()
        sources += (try? retiredFiles())?.filter { physicalSize(of: $0) < recoverableShardLimit } ?? []
        let exportFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RealmExport", isDirectory: true)
        try? FileManager.default.removeItem(at: exportFolder)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for source in sources {
            do {
                let destination = exportFolder.appendingPathComponent(source.lastPathComponent)
                try withRealm(at: source) { realm in
                    try realm.writeCopy(toFile: destination)
                }
                urls.append(destination)
            } catch {
                continue
            }
        }
        return urls
    }

    /// Deletes retired/legacy Realm files the library no longer opens, plus
    /// leftover staging copies. Safe to call on launch: it never touches the
    /// working shards or the playback cache.
    static func reclaimDisk() {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard let folder = try? databaseFolder() else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("JustCamera-retired-") || name.hasPrefix("JustCamera-legacy") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        if let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: false) {
            let staging = support.appendingPathComponent("RecordingStaging", isDirectory: true)
            if let leftovers = try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
                for file in leftovers { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    static func clearMaterializedCache() {
        guard let folder = try? cacheDirectory(),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return }
        for file in files { try? FileManager.default.removeItem(at: file) }
    }
}

/// `Result` box that is safe to fill from a helper thread.
private final class ThreadBox<T>: @unchecked Sendable {
    var result: Result<T, Error> = .failure(CocoaError(.fileReadUnknown))
}
