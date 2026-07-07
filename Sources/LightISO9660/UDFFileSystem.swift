import Foundation

final class UDFFileSystem {
    private let media: any ISOImageMedia
    private let blockSize: Int
    private var volume: UDFVolume?

    init(media: any ISOImageMedia) {
        self.media = media
        self.blockSize = media.blockSize
    }

    func load() throws {
        _ = try loadVolume()
    }

    func rootEntry() throws -> ISOEntry {
        let node = try rootNode()
        return entry(from: node, path: "/")
    }

    func entry(at path: String) throws -> ISOEntry {
        let node = try node(at: path)
        return entry(from: node, path: pathForEntry(path, name: node.name))
    }

    func children(of path: String) throws -> [ISOEntry] {
        let parent = try node(at: path)
        guard parent.isDirectory else {
            throw ISOError.notADirectory(path)
        }
        return try directoryChildren(of: parent, parentPath: pathForEntry(path, name: parent.name))
            .map { entry(from: $0, path: isoJoinPath(pathForEntry(path, name: parent.name), $0.name)) }
    }

    func contentsOfFile(at path: String) throws -> Data {
        let node = try node(at: path)
        guard !node.isDirectory else {
            throw ISOError.notAFile(path)
        }
        var reader = try fileChunks(at: path)
        var result = Data()
        while let chunk = try reader.next() {
            result.append(chunk)
        }
        return result
    }

    func fileChunks(
        at path: String,
        offset: UInt64 = 0,
        length: UInt64? = nil,
        chunkSize: Int = 64 * 1024
    ) throws -> ISOFileChunkReader {
        let node = try node(at: path)
        guard !node.isDirectory else {
            throw ISOError.notAFile(path)
        }
        guard offset <= node.size else {
            throw ISOError.invalidImage
        }
        let readableLength = length.map { min($0, node.size - offset) } ?? (node.size - offset)
        let extents = try physicalExtents(for: node)
        let sliced = sliceExtents(extents, offset: offset, length: readableLength)
        return ISOFileChunkReader(media: media, extents: sliced, chunkSize: chunkSize)
    }

    private func loadVolume() throws -> UDFVolume {
        if let volume {
            return volume
        }
        try validateVolumeRecognitionSequence()
        let anchor = try readDescriptor(block: 256)
        guard try ISOBytes.u16LE(anchor, 0) == 2 else {
            throw ISOError.unsupportedVolumeDescriptor
        }
        let mainLength = try ISOBytes.u32LE(anchor, 16)
        let mainLocation = try ISOBytes.u32LE(anchor, 20)
        let descriptorCount = Int(mainLength) / blockSize

        var partitionStartByNumber: [UInt16: UInt32] = [:]
        var partitionMaps: [UDFPartitionMap] = []
        var fileSetDescriptorExtent: UDFLongAD?
        var logicalBlockSize = blockSize

        for index in 0..<descriptorCount {
            let descriptor = try readDescriptor(block: mainLocation + UInt32(index))
            let tag = try ISOBytes.u16LE(descriptor, 0)
            if tag == 8 {
                break
            }
            switch tag {
            case 5:
                let partitionNumber = try ISOBytes.u16LE(descriptor, 22)
                let partitionStart = try ISOBytes.u32LE(descriptor, 188)
                partitionStartByNumber[partitionNumber] = partitionStart
            case 6:
                logicalBlockSize = Int(try ISOBytes.u32LE(descriptor, 212))
                fileSetDescriptorExtent = try parseLongAD(descriptor, 248)
                let mapLength = Int(try ISOBytes.u32LE(descriptor, 264))
                let mapStart = 440
                var offset = mapStart
                while offset < mapStart + mapLength {
                    let type = try ISOBytes.u8(descriptor, offset)
                    let length = Int(try ISOBytes.u8(descriptor, offset + 1))
                    guard length > 0, offset + length <= descriptor.count else {
                        throw ISOError.invalidVolumeDescriptor
                    }
                    if type == 1, length >= 6 {
                        let partitionNumber = try ISOBytes.u16LE(descriptor, offset + 4)
                        partitionMaps.append(.physical(partitionNumber: partitionNumber))
                    } else if type == 2, length >= 64 {
                        let identifier = String(decoding: descriptor.subdata(in: (offset + 5)..<min(offset + 28, descriptor.count)), as: UTF8.self)
                        if identifier.contains("UDF Metadata Partition") {
                            let partitionNumber = try ISOBytes.u16LE(descriptor, offset + 38)
                            let metadataFileLocation = try ISOBytes.u32LE(descriptor, offset + 40)
                            partitionMaps.append(.metadata(
                                partitionNumber: partitionNumber,
                                metadataFileLocation: metadataFileLocation
                            ))
                        }
                    }
                    offset += length
                }
            default:
                continue
            }
        }

        guard let fileSetDescriptorExtent else {
            throw ISOError.missingPrimaryVolumeDescriptor
        }
        guard logicalBlockSize == blockSize else {
            throw ISOError.unsupportedVolumeDescriptor
        }

        var resolvedMaps: [UDFResolvedPartitionMap] = []
        for map in partitionMaps {
            switch map {
            case let .physical(partitionNumber):
                guard let partitionStart = partitionStartByNumber[partitionNumber] else {
                    throw ISOError.invalidVolumeDescriptor
                }
                resolvedMaps.append(.physical(partitionStart: partitionStart))
            case let .metadata(partitionNumber, metadataFileLocation):
                guard let partitionStart = partitionStartByNumber[partitionNumber] else {
                    throw ISOError.invalidVolumeDescriptor
                }
                let metadataEntryBlock = partitionStart + metadataFileLocation
                let metadataEntry = try parseFileEntry(
                    descriptor: readDescriptor(block: metadataEntryBlock),
                    name: "",
                    path: "",
                    partitionReference: 0
                )
                let metadataExtents = try allocationExtents(
                    for: metadataEntry,
                    defaultPartitionReference: 0,
                    maps: [.physical(partitionStart: partitionStart)]
                )
                resolvedMaps.append(.metadata(extents: metadataExtents))
            }
        }

        let loaded = UDFVolume(
            maps: resolvedMaps,
            fileSetDescriptorExtent: fileSetDescriptorExtent
        )
        self.volume = loaded
        return loaded
    }

    private func validateVolumeRecognitionSequence() throws {
        var sawBEA = false
        var sawNSR = false
        for block in 16..<32 {
            let data = try media.read(offset: UInt64(block * blockSize), length: blockSize)
            guard data.count >= 6 else { throw ISOError.invalidImage }
            let identifier = String(decoding: data.subdata(in: 1..<6), as: UTF8.self)
            if identifier == "BEA01" { sawBEA = true }
            if identifier == "NSR02" || identifier == "NSR03" { sawNSR = true }
            if identifier == "TEA01" { break }
        }
        guard sawBEA, sawNSR else {
            throw ISOError.unsupportedVolumeDescriptor
        }
    }

    private func rootNode() throws -> UDFNode {
        let volume = try loadVolume()
        let descriptor = try readLogicalExtent(volume.fileSetDescriptorExtent, volume: volume)
        guard try ISOBytes.u16LE(descriptor, 0) == 256 else {
            throw ISOError.invalidVolumeDescriptor
        }
        let rootICB = try parseLongAD(descriptor, 400)
        return try node(for: rootICB, name: "/", path: "/")
    }

    private func node(at path: String) throws -> UDFNode {
        let components = isoNormalizePath(path)
        var current = try rootNode()
        if components.isEmpty {
            return current
        }
        for component in components {
            guard current.isDirectory else {
                throw ISOError.notADirectory(current.path)
            }
            let children = try directoryChildren(of: current, parentPath: current.path)
            guard let match = children.first(where: { $0.name.uppercased() == component.uppercased() }) else {
                throw ISOError.pathNotFound(path)
            }
            current = match
        }
        return current
    }

    private func directoryChildren(of node: UDFNode, parentPath: String) throws -> [UDFNode] {
        let data = try readNodeData(node)
        var children: [UDFNode] = []
        var offset = 0
        while offset + 38 <= data.count {
            let tag = try ISOBytes.u16LE(data, offset)
            if tag == 0 {
                break
            }
            guard tag == 257 else {
                throw ISOError.invalidDirectoryRecord
            }
            let fileCharacteristics = try ISOBytes.u8(data, offset + 18)
            let nameLength = Int(try ISOBytes.u8(data, offset + 19))
            let icb = try parseLongAD(data, offset + 20)
            let implementationUseLength = Int(try ISOBytes.u16LE(data, offset + 36))
            let nameOffset = offset + 38 + implementationUseLength
            guard nameOffset + nameLength <= data.count else {
                throw ISOError.invalidDirectoryRecord
            }
            let recordLength = roundUp(nameOffset + nameLength - offset, alignment: 4)
            guard recordLength > 0 else {
                throw ISOError.invalidDirectoryRecord
            }
            if fileCharacteristics & 0x08 == 0, nameLength > 0 {
                let nameData = data.subdata(in: nameOffset..<(nameOffset + nameLength))
                let name = decodeOSTACompressedUnicode(nameData)
                if !name.isEmpty {
                    let childPath = isoJoinPath(parentPath, name)
                    children.append(try self.node(for: icb, name: name, path: childPath))
                }
            }
            offset += recordLength
        }
        return children
    }

    private func node(for extent: UDFLongAD, name: String, path: String) throws -> UDFNode {
        let volume = try loadVolume()
        let descriptor = try readLogicalExtent(extent, volume: volume)
        return try parseFileEntry(
            descriptor: descriptor,
            name: name,
            path: path,
            partitionReference: extent.partitionReference
        )
    }

    private func parseFileEntry(
        descriptor: Data,
        name: String,
        path: String,
        partitionReference: UInt16?
    ) throws -> UDFNode {
        let tag = try ISOBytes.u16LE(descriptor, 0)
        guard tag == 261 || tag == 266 else {
            throw ISOError.invalidDirectoryRecord
        }
        let isExtended = tag == 266
        let fileType = try ISOBytes.u8(descriptor, 27)
        let flags = try ISOBytes.u16LE(descriptor, 34)
        let size = try ISOBytes.u64LE(descriptor, 56)
        let lengthOfExtendedAttributesOffset = isExtended ? 208 : 168
        let allocationStartOffset = isExtended ? 216 : 176
        let lengthOfExtendedAttributes = Int(try ISOBytes.u32LE(descriptor, lengthOfExtendedAttributesOffset))
        let lengthOfAllocationDescriptors = Int(try ISOBytes.u32LE(descriptor, lengthOfExtendedAttributesOffset + 4))
        let allocationStart = allocationStartOffset + lengthOfExtendedAttributes
        guard allocationStart + lengthOfAllocationDescriptors <= descriptor.count else {
            throw ISOError.invalidDirectoryRecord
        }
        let allocationData = descriptor.subdata(in: allocationStart..<(allocationStart + lengthOfAllocationDescriptors))
        return UDFNode(
            name: name,
            path: path,
            isDirectory: fileType == 4,
            size: size,
            partitionReference: partitionReference,
            allocationType: flags & 0x0007,
            allocationData: allocationData
        )
    }

    private func readNodeData(_ node: UDFNode) throws -> Data {
        if node.allocationType == 3 {
            return node.allocationData
        }
        let extents = try physicalExtents(for: node)
        var result = Data()
        for extent in extents {
            guard extent.length <= UInt64(Int.max) else { throw ISOError.fileTooLarge }
            result.append(try media.read(offset: extent.offset, length: Int(extent.length)))
        }
        return result
    }

    private func physicalExtents(for node: UDFNode) throws -> [ISOFileChunkReader.Extent] {
        let volume = try loadVolume()
        return try allocationExtents(
            for: node,
            defaultPartitionReference: node.partitionReference,
            maps: volume.maps
        )
    }

    private func allocationExtents(
        for node: UDFNode,
        defaultPartitionReference: UInt16?,
        maps: [UDFResolvedPartitionMap]
    ) throws -> [ISOFileChunkReader.Extent] {
        switch node.allocationType {
        case 0:
            return try stride(from: 0, to: node.allocationData.count, by: 8).compactMap { offset in
                guard offset + 8 <= node.allocationData.count else { return nil }
                let rawLength = try ISOBytes.u32LE(node.allocationData, offset)
                let location = try ISOBytes.u32LE(node.allocationData, offset + 4)
                let length = UInt64(rawLength & 0x3FFF_FFFF)
                guard length > 0 else { return nil }
                guard let partitionReference = defaultPartitionReference else {
                    throw ISOError.invalidDirectoryRecord
                }
                let block = try physicalBlock(for: location, partitionReference: partitionReference, maps: maps)
                return ISOFileChunkReader.Extent(offset: UInt64(block) * UInt64(blockSize), length: length)
            }
        case 1:
            return try stride(from: 0, to: node.allocationData.count, by: 16).compactMap { offset in
                guard offset + 16 <= node.allocationData.count else { return nil }
                let extent = try parseLongAD(node.allocationData, offset)
                let length = UInt64(extent.length & 0x3FFF_FFFF)
                guard length > 0 else { return nil }
                let block = try physicalBlock(
                    for: extent.location,
                    partitionReference: extent.partitionReference,
                    maps: maps
                )
                return ISOFileChunkReader.Extent(offset: UInt64(block) * UInt64(blockSize), length: length)
            }
        case 3:
            return []
        default:
            throw ISOError.unsupportedVolumeDescriptor
        }
    }

    private func readLogicalExtent(_ extent: UDFLongAD, volume: UDFVolume) throws -> Data {
        let block = try physicalBlock(
            for: extent.location,
            partitionReference: extent.partitionReference,
            maps: volume.maps
        )
        guard UInt64(extent.length) <= UInt64(Int.max) else {
            throw ISOError.fileTooLarge
        }
        return try media.read(offset: UInt64(block) * UInt64(blockSize), length: Int(extent.length))
    }

    private func physicalBlock(
        for logicalBlock: UInt32,
        partitionReference: UInt16,
        maps: [UDFResolvedPartitionMap]
    ) throws -> UInt32 {
        guard Int(partitionReference) < maps.count else {
            throw ISOError.invalidDirectoryRecord
        }
        switch maps[Int(partitionReference)] {
        case let .physical(partitionStart):
            return partitionStart + logicalBlock
        case let .metadata(extents):
            let byteOffset = UInt64(logicalBlock) * UInt64(blockSize)
            var cursor: UInt64 = 0
            for extent in extents {
                if byteOffset < cursor + extent.length {
                    let insideExtent = byteOffset - cursor
                    return UInt32((extent.offset + insideExtent) / UInt64(blockSize))
                }
                cursor += extent.length
            }
            throw ISOError.invalidDirectoryRecord
        }
    }

    private func readDescriptor(block: UInt32) throws -> Data {
        try media.read(offset: UInt64(block) * UInt64(blockSize), length: blockSize)
    }

    private func parseLongAD(_ data: Data, _ offset: Int) throws -> UDFLongAD {
        UDFLongAD(
            length: try ISOBytes.u32LE(data, offset),
            location: try ISOBytes.u32LE(data, offset + 4),
            partitionReference: try ISOBytes.u16LE(data, offset + 8)
        )
    }

    private func entry(from node: UDFNode, path: String) -> ISOEntry {
        ISOEntry(
            name: path == "/" ? "/" : node.name,
            path: path,
            isDirectory: node.isDirectory,
            size: node.size,
            extentLocation: 0
        )
    }

    private func pathForEntry(_ path: String, name: String) -> String {
        isoNormalizePath(path).isEmpty ? "/" : path
    }

    private func sliceExtents(
        _ extents: [ISOFileChunkReader.Extent],
        offset: UInt64,
        length: UInt64
    ) -> [ISOFileChunkReader.Extent] {
        var skipped = offset
        var remaining = length
        var result: [ISOFileChunkReader.Extent] = []
        for extent in extents {
            guard remaining > 0 else { break }
            if skipped >= extent.length {
                skipped -= extent.length
                continue
            }
            let start = skipped
            let readable = min(extent.length - start, remaining)
            result.append(ISOFileChunkReader.Extent(offset: extent.offset + start, length: readable))
            remaining -= readable
            skipped = 0
        }
        return result
    }

    private func decodeOSTACompressedUnicode(_ data: Data) -> String {
        guard let compressionID = data.first else {
            return ""
        }
        let payload = data.dropFirst()
        if compressionID == 8 {
            return String(decoding: payload, as: UTF8.self)
        }
        if compressionID == 16 {
            var scalars = String.UnicodeScalarView()
            var index = payload.startIndex
            while index < payload.endIndex {
                let next = payload.index(after: index)
                guard next < payload.endIndex else { break }
                let value = (UInt16(payload[index]) << 8) | UInt16(payload[next])
                if let scalar = UnicodeScalar(value) {
                    scalars.append(scalar)
                }
                index = payload.index(after: next)
            }
            return String(scalars)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func roundUp(_ value: Int, alignment: Int) -> Int {
        ((value + alignment - 1) / alignment) * alignment
    }
}

private struct UDFVolume {
    let maps: [UDFResolvedPartitionMap]
    let fileSetDescriptorExtent: UDFLongAD
}

private struct UDFLongAD {
    let length: UInt32
    let location: UInt32
    let partitionReference: UInt16
}

private struct UDFNode {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: UInt64
    let partitionReference: UInt16?
    let allocationType: UInt16
    let allocationData: Data
}

private enum UDFPartitionMap {
    case physical(partitionNumber: UInt16)
    case metadata(partitionNumber: UInt16, metadataFileLocation: UInt32)
}

private enum UDFResolvedPartitionMap {
    case physical(partitionStart: UInt32)
    case metadata(extents: [ISOFileChunkReader.Extent])
}
