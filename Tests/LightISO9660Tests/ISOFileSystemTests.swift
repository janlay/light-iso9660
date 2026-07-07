import Foundation
import XCTest
@testable import LightISO9660

final class ISOFileSystemTests: XCTestCase {
    func testReadsRootDirectoryAndFileContents() throws {
        let image = try makeTestISOImage()
        let media = DataISOImageMedia(data: image)
        let fs = ISOFileSystem(media: media)

        let rootChildren = try fs.children(of: "/")
        XCTAssertEqual(Set(rootChildren.map(\.name)), Set(["README.TXT", "MUSIC"]))
        XCTAssertEqual(try fs.children(of: "/music").map(\.name), ["SONG.TXT"])
        XCTAssertEqual(try fs.contentsOfFile(at: "/readme.txt"), Data("Hello ISO\n".utf8))
    }

    func testFileChunks() throws {
        let image = try makeTestISOImage()
        let media = DataISOImageMedia(data: image)
        let fs = ISOFileSystem(media: media)

        var reader = try fs.fileChunks(at: "/README.TXT", chunkSize: 4)
        var chunks: [Data] = []
        while let chunk = try reader.next() {
            chunks.append(chunk)
        }
        XCTAssertEqual(chunks, [
            Data("Hell".utf8),
            Data("o IS".utf8),
            Data("O\n".utf8)
        ])
    }

    func testReadsFileBackedISOImage() throws {
        let isoURL = try makeOnDiskISOImage()
        let fs = try ISOFileSystem(url: isoURL)

        let rootChildren = try fs.children(of: "/")
        XCTAssertEqual(Set(rootChildren.map(\.name)), Set(["README.TXT", "MUSIC"]))
        XCTAssertEqual(try fs.children(of: "/music").map(\.name), ["SONG.TXT"])
        XCTAssertEqual(try fs.contentsOfFile(at: "/music/song.txt"), Data("Track 01\n".utf8))
    }

    func testReadsUDFImageCreatedByHdiutil() throws {
        let isoURL = try makeOnDiskUDFImage()
        let fs = try ISOFileSystem(url: isoURL)

        let rootChildren = try fs.children(of: "/")
        XCTAssertEqual(rootChildren.map(\.name), ["VIDEO"])
        XCTAssertEqual(try fs.children(of: "/video").map(\.name), ["CLIP.TXT"])
        XCTAssertEqual(try fs.contentsOfFile(at: "/video/clip.txt"), Data("hello udf\n".utf8))
    }
}

private final class DataISOImageMedia: ISOImageMedia {
    let data: Data
    let length: UInt64
    let blockSize: Int = 2048

    init(data: Data) {
        self.data = data
        self.length = UInt64(data.count)
    }

    func read(offset: UInt64, length: Int) throws -> Data {
        let start = Int(offset)
        guard start >= 0, start <= data.count else {
            return Data()
        }
        let end = min(data.count, start + length)
        return data.subdata(in: start..<end)
    }
}

private func makeTestISOImage() throws -> Data {
    let blockSize = 2048
    let totalSectors = 25
    var image = Data(repeating: 0, count: blockSize * totalSectors)

    let rootDirectorySector = 20
    let musicDirectorySector = 21
    let readmeSector = 22
    let songSector = 23
    let pathTableSector = 18

    let fileData = Data("Hello ISO\n".utf8)
    let musicFileData = Data("Track 01\n".utf8)

    let rootDirectory = makeDirectorySector(records: [
        makeDirectoryRecord(identifier: Data([0x00]), extentLocation: UInt32(rootDirectorySector), dataLength: UInt32(blockSize), flags: 0x02),
        makeDirectoryRecord(identifier: Data([0x01]), extentLocation: UInt32(rootDirectorySector), dataLength: UInt32(blockSize), flags: 0x02),
        makeDirectoryRecord(identifier: Data("README.TXT;1".utf8), extentLocation: UInt32(readmeSector), dataLength: UInt32(fileData.count), flags: 0x00),
        makeDirectoryRecord(identifier: Data("MUSIC".utf8), extentLocation: UInt32(musicDirectorySector), dataLength: UInt32(blockSize), flags: 0x02)
    ], blockSize: blockSize)

    let musicDirectory = makeDirectorySector(records: [
        makeDirectoryRecord(identifier: Data([0x00]), extentLocation: UInt32(musicDirectorySector), dataLength: UInt32(blockSize), flags: 0x02),
        makeDirectoryRecord(identifier: Data([0x01]), extentLocation: UInt32(rootDirectorySector), dataLength: UInt32(blockSize), flags: 0x02),
        makeDirectoryRecord(identifier: Data("SONG.TXT;1".utf8), extentLocation: UInt32(songSector), dataLength: UInt32(musicFileData.count), flags: 0x00)
    ], blockSize: blockSize)

    let pathTable = makePathTableEntry(extentLocation: UInt32(rootDirectorySector))

    image.replaceSubrange((rootDirectorySector * blockSize)..<((rootDirectorySector + 1) * blockSize), with: rootDirectory)
    image.replaceSubrange((musicDirectorySector * blockSize)..<((musicDirectorySector + 1) * blockSize), with: musicDirectory)
    image.replaceSubrange((readmeSector * blockSize)..<((readmeSector + 1) * blockSize), with: fileData + Data(repeating: 0, count: blockSize - fileData.count))
    image.replaceSubrange((songSector * blockSize)..<((songSector + 1) * blockSize), with: musicFileData + Data(repeating: 0, count: blockSize - musicFileData.count))
    image.replaceSubrange((pathTableSector * blockSize)..<((pathTableSector + 1) * blockSize), with: pathTable + Data(repeating: 0, count: blockSize - pathTable.count))
    image.replaceSubrange((16 * blockSize)..<((16 + 1) * blockSize), with: makePrimaryVolumeDescriptor(
        totalSectors: UInt32(totalSectors),
        blockSize: UInt16(blockSize),
        pathTableSize: UInt32(pathTable.count),
        pathTableLocation: UInt32(pathTableSector),
        rootDirectorySector: UInt32(rootDirectorySector),
        rootDirectorySize: UInt32(blockSize)
    ))
    image.replaceSubrange((17 * blockSize)..<((17 + 1) * blockSize), with: makeVolumeDescriptorTerminator())

    return image
}

private func makeOnDiskISOImage() throws -> URL {
    let fileManager = FileManager.default
    let tempRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let isoURL = tempRoot.appendingPathComponent("sample.iso")
    try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    try makeTestISOImage().write(to: isoURL)
    return isoURL
}

private func makeOnDiskUDFImage() throws -> URL {
    let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
    guard FileManager.default.fileExists(atPath: hdiutil.path) else {
        throw XCTSkip("hdiutil is not available")
    }

    let fileManager = FileManager.default
    let tempRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let sourceURL = tempRoot.appendingPathComponent("source", isDirectory: true)
    let videoURL = sourceURL.appendingPathComponent("VIDEO", isDirectory: true)
    let isoURL = tempRoot.appendingPathComponent("sample.iso")
    try fileManager.createDirectory(at: videoURL, withIntermediateDirectories: true)
    try Data("hello udf\n".utf8).write(to: videoURL.appendingPathComponent("CLIP.TXT"))

    let process = Process()
    process.executableURL = hdiutil
    process.arguments = ["makehybrid", "-quiet", "-udf", "-o", isoURL.path, sourceURL.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw XCTSkip("hdiutil failed to create UDF image")
    }
    return isoURL
}

private func makePrimaryVolumeDescriptor(
    totalSectors: UInt32,
    blockSize: UInt16,
    pathTableSize: UInt32,
    pathTableLocation: UInt32,
    rootDirectorySector: UInt32,
    rootDirectorySize: UInt32
) -> Data {
    var data = Data(repeating: 0, count: 2048)
    data[0] = 1
    data.replaceSubrange(1..<6, with: Data("CD001".utf8))
    data[6] = 1
    writeFixedString("LIGHT-ISO9660", to: &data, offset: 40, length: 32)
    writeLE32(totalSectors, to: &data, offset: 80)
    writeBE32(totalSectors, to: &data, offset: 84)
    writeLE16(1, to: &data, offset: 120)
    writeBE16(1, to: &data, offset: 122)
    writeLE16(1, to: &data, offset: 124)
    writeBE16(1, to: &data, offset: 126)
    writeLE16(blockSize, to: &data, offset: 128)
    writeBE16(blockSize, to: &data, offset: 130)
    writeLE32(pathTableSize, to: &data, offset: 132)
    writeBE32(pathTableSize, to: &data, offset: 136)
    writeLE32(pathTableLocation, to: &data, offset: 140)
    writeLE32(0, to: &data, offset: 144)
    writeBE32(pathTableLocation, to: &data, offset: 148)
    writeBE32(0, to: &data, offset: 152)
    let rootRecord = makeDirectoryRecord(
        identifier: Data([0x00]),
        extentLocation: rootDirectorySector,
        dataLength: rootDirectorySize,
        flags: 0x02
    )
    data.replaceSubrange(156..<(156 + rootRecord.count), with: rootRecord)
    data[881] = 1
    return data
}

private func makeVolumeDescriptorTerminator() -> Data {
    var data = Data(repeating: 0, count: 2048)
    data[0] = 255
    data.replaceSubrange(1..<6, with: Data("CD001".utf8))
    data[6] = 1
    return data
}

private func makePathTableEntry(extentLocation: UInt32) -> Data {
    var data = Data()
    data.append(1)
    data.append(0)
    data.append(contentsOf: le32(extentLocation))
    data.append(contentsOf: le16(1))
    return data
}

private func makeDirectorySector(records: [Data], blockSize: Int) -> Data {
    var data = Data()
    for record in records {
        data.append(record)
    }
    data.append(Data(repeating: 0, count: blockSize - data.count))
    return data
}

private func makeDirectoryRecord(identifier: Data, extentLocation: UInt32, dataLength: UInt32, flags: UInt8) -> Data {
    var data = Data(repeating: 0, count: 33)
    data[1] = 0
    data.replaceSubrange(2..<6, with: le32(extentLocation))
    data.replaceSubrange(6..<10, with: be32(extentLocation))
    data.replaceSubrange(10..<14, with: le32(dataLength))
    data.replaceSubrange(14..<18, with: be32(dataLength))
    data.replaceSubrange(18..<25, with: Data(repeating: 0, count: 7))
    data[25] = flags
    data[26] = 0
    data[27] = 0
    data.replaceSubrange(28..<30, with: le16(1))
    data.replaceSubrange(30..<32, with: be16(1))
    data[32] = UInt8(identifier.count)
    data.append(identifier)
    if identifier.count.isMultiple(of: 2) {
        data.append(0)
    }
    data[0] = UInt8(data.count)
    return data
}

private func writeFixedString(_ string: String, to data: inout Data, offset: Int, length: Int) {
    let bytes = Array(string.utf8.prefix(length))
    data.replaceSubrange(offset..<(offset + length), with: bytes + Array(repeating: 0x20, count: length - bytes.count))
}

private func writeLE16(_ value: UInt16, to data: inout Data, offset: Int) {
    data.replaceSubrange(offset..<(offset + 2), with: le16(value))
}

private func writeBE16(_ value: UInt16, to data: inout Data, offset: Int) {
    data.replaceSubrange(offset..<(offset + 2), with: be16(value))
}

private func writeLE32(_ value: UInt32, to data: inout Data, offset: Int) {
    data.replaceSubrange(offset..<(offset + 4), with: le32(value))
}

private func writeBE32(_ value: UInt32, to data: inout Data, offset: Int) {
    data.replaceSubrange(offset..<(offset + 4), with: be32(value))
}

private func le16(_ value: UInt16) -> [UInt8] {
    [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)]
}

private func be16(_ value: UInt16) -> [UInt8] {
    [UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
}

private func le32(_ value: UInt32) -> [UInt8] {
    [
        UInt8(value & 0xff),
        UInt8((value >> 8) & 0xff),
        UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff)
    ]
}

private func be32(_ value: UInt32) -> [UInt8] {
    [
        UInt8((value >> 24) & 0xff),
        UInt8((value >> 16) & 0xff),
        UInt8((value >> 8) & 0xff),
        UInt8(value & 0xff)
    ]
}
