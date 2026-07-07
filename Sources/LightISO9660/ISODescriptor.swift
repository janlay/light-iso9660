import Foundation

struct VolumeDescriptor {
    let logicalBlockSize: Int
    let volumeSpaceSize: UInt32
    let rootDirectoryRecord: DirectoryRecord
}

struct DirectoryRecord {
    let extentLocation: UInt32
    let dataLength: UInt32
    let flags: UInt8
    let identifier: String

    var isDirectory: Bool {
        flags & 0x02 != 0
    }
}

public struct ISOEntry {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let size: UInt64
    public let extentLocation: UInt32

    public init(name: String, path: String, isDirectory: Bool, size: UInt64, extentLocation: UInt32) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.extentLocation = extentLocation
    }
}

public struct ISOFileChunkReader {
    private let media: any ISOImageMedia
    private let extents: [Extent]
    private let chunkSize: Int
    private var extentIndex: Int
    private var extentCursor: UInt64

    struct Extent {
        let offset: UInt64
        let length: UInt64
    }

    public init(media: any ISOImageMedia, extentOffset: UInt64, length: UInt64, chunkSize: Int) {
        self.init(
            media: media,
            extents: [Extent(offset: extentOffset, length: length)],
            chunkSize: chunkSize
        )
    }

    init(media: any ISOImageMedia, extents: [Extent], chunkSize: Int) {
        self.media = media
        self.extents = extents.filter { $0.length > 0 }
        self.chunkSize = max(1, chunkSize)
        self.extentIndex = 0
        self.extentCursor = 0
    }

    public mutating func next() throws -> Data? {
        while extentIndex < extents.count, extentCursor >= extents[extentIndex].length {
            extentIndex += 1
            extentCursor = 0
        }
        guard extentIndex < extents.count else {
            return nil
        }
        let extent = extents[extentIndex]
        let remaining = extent.length - extentCursor
        let requested = min(UInt64(chunkSize), remaining)
        guard requested <= UInt64(Int.max) else {
            throw ISOError.fileTooLarge
        }
        let data = try media.read(offset: extent.offset + extentCursor, length: Int(requested))
        extentCursor += UInt64(data.count)
        if data.isEmpty {
            extentIndex += 1
            extentCursor = 0
        }
        return data
    }
}
