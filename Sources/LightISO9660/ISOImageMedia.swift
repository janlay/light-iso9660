import Foundation

public protocol ISOImageMedia {
    var length: UInt64 { get }
    var blockSize: Int { get }
    func read(offset: UInt64, length: Int) throws -> Data
}

public final class FileISOImageMedia: ISOImageMedia {
    public let length: UInt64
    public let blockSize: Int

    private let handle: FileHandle

    public init(url: URL, blockSize: Int = 2048) throws {
        let handle = try FileHandle(forReadingFrom: url)
        self.handle = handle
        self.blockSize = blockSize
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        self.length = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
    }

    deinit {
        try? handle.close()
    }

    public func read(offset: UInt64, length: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: length) ?? Data()
    }
}
