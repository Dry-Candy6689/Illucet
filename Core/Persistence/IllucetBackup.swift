import Foundation

/// The combined file uses the same allowlisted fields as the individual
/// exports. It deliberately carries no login, transfer or profile identity.
struct IllucetBackup: Codable, Sendable {
    enum Failure: LocalizedError {
        case tooLarge, incognito, unavailable
        var errorDescription: String? {
            switch self {
            case .tooLarge: "The combined backup exceeds the file size limit."
            case .incognito: "Leave Incognito to save or restore your Flow history."
            case .unavailable: "Unlock your device and check that your Flow profile is available."
            }
        }
    }

    static let identifier = "Illucet.Backup"
    static let maximumBytes = WatchHistoryArchive.maximumBytes + PreferencesBackup.maximumBytes
        + WatchPreferences.maximumBytes + 4096

    let format: String
    let version: Int
    let illucet: PreferencesBackup
    let flow: WatchPreferences
    let history: WatchHistoryArchive
    let upload: UploadOptions

    init(illucet: PreferencesBackup, flow: WatchPreferences, history: WatchHistoryArchive, upload: UploadOptions) {
        format = Self.identifier
        version = 1
        self.illucet = illucet
        self.flow = flow
        self.history = history
        var options = upload
        // Permission to send a file immediately is specific to the device and account.
        options.quickUpload = false
        self.upload = options
    }

    private func validated() throws -> Self {
        guard format == Self.identifier else { throw PreferencesBackup.BackupError.invalidFile }
        guard version == 1 else { throw PreferencesBackup.BackupError.unsupportedVersion }
        let settings = try PreferencesBackup.decode(illucet.encoded())
        _ = try flow.encoded()
        try history.validate(allowEmpty: true)
        return Self(illucet: settings, flow: flow, history: history, upload: upload)
    }

    @concurrent func encoded() async throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(validated())
        guard data.count <= Self.maximumBytes else { throw IllucetBackup.Failure.tooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw IllucetBackup.Failure.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Self.self, from: data).validated()
    }
}

/// Each import screen accepts its original format and the combined backup.
/// File access and parsing stay off the player and UI thread.
enum BackupFile: Sendable {
    enum Kind { case illucet, flow, history }
    case illucet(PreferencesBackup)
    case flow(WatchPreferences)
    case history(WatchHistoryArchive)
    case combined(IllucetBackup)

    @concurrent static func read(from url: URL, expecting kind: Kind) async throws -> Self {
        struct Header: Decodable { let format: String }
        let data = try contents(of: url, maximumBytes: IllucetBackup.maximumBytes,
                                sizeError: IllucetBackup.Failure.tooLarge)
        if try JSONDecoder().decode(Header.self, from: data).format == IllucetBackup.identifier {
            return .combined(try IllucetBackup.decode(data))
        }
        switch kind {
        case .illucet: return .illucet(try PreferencesBackup.decode(data))
        case .flow: return .flow(try WatchPreferences.decode(data))
        case .history: return .history(try WatchHistoryArchive.decode(data))
        }
    }

    static func contents(of url: URL, maximumBytes: Int, sizeError: any Error) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true else { throw CocoaError(.fileReadCorruptFile) }
        if let size = info.fileSize, size > maximumBytes { throw sizeError }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: min(256 * 1024, maximumBytes + 1 - data.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= maximumBytes else { throw sizeError }
            data.append(chunk)
        }
        return data
    }
}
