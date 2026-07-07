import Foundation

public final class ISOFileSystem {
    private enum Backend {
        case iso(VolumeDescriptor)
        case udf(UDFFileSystem)
    }

    private let media: any ISOImageMedia
    private var volumeDescriptor: VolumeDescriptor?
    private var backend: Backend?

    public init(media: any ISOImageMedia) {
        self.media = media
    }

    public convenience init(url: URL, blockSize: Int = 2048) throws {
        self.init(media: try FileISOImageMedia(url: url, blockSize: blockSize))
    }

    public func load() throws {
        _ = try loadBackend()
    }

    public func rootEntry() throws -> ISOEntry {
        switch try loadBackend() {
        case let .iso(descriptor):
            return entry(from: descriptor.rootDirectoryRecord, path: "/")
        case let .udf(filesystem):
            return try filesystem.rootEntry()
        }
    }

    public func entry(at path: String) throws -> ISOEntry {
        if case let .udf(filesystem) = try loadBackend() {
            return try filesystem.entry(at: path)
        }
        let descriptor = try loadVolumeDescriptor()
        let components = isoNormalizePath(path)
        if components.isEmpty {
            return entry(from: descriptor.rootDirectoryRecord, path: "/")
        }

        var currentRecord = descriptor.rootDirectoryRecord
        var currentPath = "/"
        for component in components {
            let children = try directoryRecords(in: currentRecord)
            guard let match = children.first(where: { isoBaseIdentifierName($0.identifier) == isoUppercaseName(component) }) else {
                throw ISOError.pathNotFound(path)
            }
            currentRecord = match
            currentPath = isoJoinPath(currentPath, entryName(for: match))
        }
        return entry(from: currentRecord, path: currentPath)
    }

    public func children(of path: String) throws -> [ISOEntry] {
        if case let .udf(filesystem) = try loadBackend() {
            return try filesystem.children(of: path)
        }
        let record = try entry(at: path)
        guard record.isDirectory else {
            throw ISOError.notADirectory(path)
        }

        let descriptor = try loadVolumeDescriptor()
        let directoryRecord = try directoryRecord(for: path, fallback: descriptor.rootDirectoryRecord)
        let children = try directoryRecords(in: directoryRecord)
        return children.map { entry(from: $0, path: isoJoinPath(record.path, entryName(for: $0))) }
    }

    public func contentsOfFile(at path: String) throws -> Data {
        if case let .udf(filesystem) = try loadBackend() {
            return try filesystem.contentsOfFile(at: path)
        }
        let entry = try self.entry(at: path)
        guard !entry.isDirectory else {
            throw ISOError.notAFile(path)
        }

        let descriptor = try loadVolumeDescriptor()
        let byteOffset = UInt64(entry.extentLocation) * UInt64(descriptor.logicalBlockSize)
        return try readExtent(offset: byteOffset, length: entry.size)
    }

    public func fileChunks(
        at path: String,
        offset: UInt64 = 0,
        length: UInt64? = nil,
        chunkSize: Int = 64 * 1024
    ) throws -> ISOFileChunkReader {
        if case let .udf(filesystem) = try loadBackend() {
            return try filesystem.fileChunks(at: path, offset: offset, length: length, chunkSize: chunkSize)
        }
        let entry = try self.entry(at: path)
        guard !entry.isDirectory else {
            throw ISOError.notAFile(path)
        }

        let descriptor = try loadVolumeDescriptor()
        let byteOffset = UInt64(entry.extentLocation) * UInt64(descriptor.logicalBlockSize)
        let fileLength = entry.size
        guard offset <= fileLength else {
            throw ISOError.invalidImage
        }
        let readableLength = length.map { min($0, fileLength - offset) } ?? (fileLength - offset)
        return ISOFileChunkReader(
            media: media,
            extentOffset: byteOffset + offset,
            length: readableLength,
            chunkSize: chunkSize
        )
    }

    private func loadBackend() throws -> Backend {
        if let backend {
            return backend
        }
        let blockSize = media.blockSize
        let data = try media.read(offset: UInt64(16 * blockSize), length: blockSize)
        guard data.count >= 7 else {
            throw ISOError.invalidImage
        }
        if try ISOBytes.fixedString(data, 1, length: 5) == "CD001" {
            let descriptor = try loadVolumeDescriptor()
            let loaded = Backend.iso(descriptor)
            backend = loaded
            return loaded
        }
        let volumeRecognitionIdentifier = try ISOBytes.fixedString(data, 1, length: 5)
        if volumeRecognitionIdentifier == "BEA01" {
            let filesystem = UDFFileSystem(media: media)
            try filesystem.load()
            let loaded = Backend.udf(filesystem)
            backend = loaded
            return loaded
        }
        throw ISOError.unsupportedVolumeDescriptor
    }

    private func loadVolumeDescriptor() throws -> VolumeDescriptor {
        if let volumeDescriptor {
            return volumeDescriptor
        }

        let blockSize = media.blockSize
        let offset = UInt64(16 * blockSize)
        let data = try media.read(offset: offset, length: blockSize)
        guard data.count >= blockSize else {
            throw ISOError.invalidImage
        }
        guard try ISOBytes.u8(data, 0) == 1 else {
            throw ISOError.unsupportedVolumeDescriptor
        }
        guard try ISOBytes.fixedString(data, 1, length: 5) == "CD001" else {
            throw ISOError.invalidVolumeDescriptor
        }
        guard try ISOBytes.u8(data, 6) == 1 else {
            throw ISOError.invalidVolumeDescriptor
        }

        let logicalBlockSize = Int(try ISOBytes.u16LE(data, 128))
        let volumeSpaceSize = try ISOBytes.u32LE(data, 80)
        let rootRecordData = data.subdata(in: 156..<min(data.count, 190))
        let rootRecord = try parseDirectoryRecord(rootRecordData, offset: 0)

        let descriptor = VolumeDescriptor(
            logicalBlockSize: logicalBlockSize,
            volumeSpaceSize: volumeSpaceSize,
            rootDirectoryRecord: rootRecord
        )
        volumeDescriptor = descriptor
        return descriptor
    }

    private func directoryRecord(for path: String, fallback: DirectoryRecord) throws -> DirectoryRecord {
        let descriptor = try loadVolumeDescriptor()
        let components = isoNormalizePath(path)
        if components.isEmpty {
            return fallback
        }

        var currentRecord = descriptor.rootDirectoryRecord
        for component in components {
            let children = try directoryRecords(in: currentRecord)
            guard let match = children.first(where: { isoBaseIdentifierName($0.identifier) == isoUppercaseName(component) }) else {
                throw ISOError.pathNotFound(path)
            }
            currentRecord = match
        }
        return currentRecord
    }

    private func readExtent(offset: UInt64, length: UInt64) throws -> Data {
        guard length <= UInt64(Int.max) else {
            throw ISOError.fileTooLarge
        }
        var remaining = Int(length)
        var cursor = offset
        var result = Data()
        result.reserveCapacity(remaining)

        while remaining > 0 {
            let chunk = try media.read(offset: cursor, length: remaining)
            if chunk.isEmpty {
                break
            }
            result.append(chunk)
            cursor += UInt64(chunk.count)
            remaining -= chunk.count
        }

        return result
    }

    private func directoryRecords(in directory: DirectoryRecord) throws -> [DirectoryRecord] {
        let descriptor = try loadVolumeDescriptor()
        let blockSize = descriptor.logicalBlockSize
        let start = UInt64(directory.extentLocation) * UInt64(blockSize)
        let data = try readExtent(offset: start, length: UInt64(directory.dataLength))
        var records: [DirectoryRecord] = []
        var offset = 0

        while offset < data.count {
            let length = Int(data[data.index(data.startIndex, offsetBy: offset)])
            if length == 0 {
                let nextSector = ((offset / blockSize) + 1) * blockSize
                if nextSector <= offset {
                    break
                }
                offset = nextSector
                continue
            }

            guard offset + length <= data.count else {
                throw ISOError.invalidDirectoryRecord
            }

            let recordData = data.subdata(in: offset..<(offset + length))
            let record = try parseDirectoryRecord(recordData, offset: 0)
            if record.identifier != "\u{0}" && record.identifier != "\u{1}" {
                records.append(record)
            }
            offset += length
        }

        return records
    }

    private func parseDirectoryRecord(_ data: Data, offset: Int) throws -> DirectoryRecord {
        guard data.count >= 34 else {
            throw ISOError.invalidDirectoryRecord
        }

        let extentLocation = try ISOBytes.u32LE(data, offset + 2)
        let dataLength = try ISOBytes.u32LE(data, offset + 10)
        let flags = try ISOBytes.u8(data, offset + 25)
        let identifierLength = Int(try ISOBytes.u8(data, offset + 32))
        let identifierOffset = offset + 33
        guard identifierOffset + identifierLength <= data.count else {
            throw ISOError.invalidDirectoryRecord
        }

        let identifierData = data.subdata(in: identifierOffset..<(identifierOffset + identifierLength))
        let identifier: String
        if identifierLength == 1, identifierData.first == 0x00 {
            identifier = "\u{0}"
        } else if identifierLength == 1, identifierData.first == 0x01 {
            identifier = "\u{1}"
        } else {
            identifier = String(decoding: identifierData, as: UTF8.self)
        }

        return DirectoryRecord(
            extentLocation: extentLocation,
            dataLength: dataLength,
            flags: flags,
            identifier: identifier
        )
    }

    private func entry(from record: DirectoryRecord, path: String) -> ISOEntry {
        ISOEntry(
            name: path == "/" ? "/" : entryName(for: record),
            path: path,
            isDirectory: record.isDirectory,
            size: UInt64(record.dataLength),
            extentLocation: record.extentLocation
        )
    }

    private func entryName(for record: DirectoryRecord) -> String {
        if record.identifier == "\u{0}" {
            return "."
        }
        if record.identifier == "\u{1}" {
            return ".."
        }
        return isoBaseIdentifierName(record.identifier)
    }
}
