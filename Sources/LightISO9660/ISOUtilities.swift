import Foundation

enum ISOBytes {
    static func u8(_ data: Data, _ offset: Int) throws -> UInt8 {
        guard offset >= 0, offset < data.count else { throw ISOError.invalidImage }
        return data[data.index(data.startIndex, offsetBy: offset)]
    }

    static func u16LE(_ data: Data, _ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 1 < data.count else { throw ISOError.invalidImage }
        return UInt16(data[data.index(data.startIndex, offsetBy: offset)])
            | (UInt16(data[data.index(data.startIndex, offsetBy: offset + 1)]) << 8)
    }

    static func u16BE(_ data: Data, _ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 1 < data.count else { throw ISOError.invalidImage }
        return (UInt16(data[data.index(data.startIndex, offsetBy: offset)]) << 8)
            | UInt16(data[data.index(data.startIndex, offsetBy: offset + 1)])
    }

    static func u32LE(_ data: Data, _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 3 < data.count else { throw ISOError.invalidImage }
        return UInt32(data[data.index(data.startIndex, offsetBy: offset)])
            | (UInt32(data[data.index(data.startIndex, offsetBy: offset + 1)]) << 8)
            | (UInt32(data[data.index(data.startIndex, offsetBy: offset + 2)]) << 16)
            | (UInt32(data[data.index(data.startIndex, offsetBy: offset + 3)]) << 24)
    }

    static func u32BE(_ data: Data, _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 3 < data.count else { throw ISOError.invalidImage }
        return (UInt32(data[data.index(data.startIndex, offsetBy: offset)]) << 24)
            | (UInt32(data[data.index(data.startIndex, offsetBy: offset + 1)]) << 16)
            | (UInt32(data[data.index(data.startIndex, offsetBy: offset + 2)]) << 8)
            | UInt32(data[data.index(data.startIndex, offsetBy: offset + 3)])
    }

    static func u64LE(_ data: Data, _ offset: Int) throws -> UInt64 {
        guard offset >= 0, offset + 7 < data.count else { throw ISOError.invalidImage }
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(data[data.index(data.startIndex, offsetBy: offset + index)]) << UInt64(index * 8)
        }
        return value
    }

    static func fixedString(_ data: Data, _ offset: Int, length: Int) throws -> String {
        guard offset >= 0, offset + length <= data.count else { throw ISOError.invalidImage }
        let slice = data.subdata(in: offset..<(offset + length))
        let stripped = slice.prefix { $0 != 0x00 && $0 != 0x20 }
        return String(decoding: stripped, as: UTF8.self)
    }
}

func isoUppercaseName(_ value: String) -> String {
    value.uppercased()
}

func isoJoinPath(_ parent: String, _ name: String) -> String {
    if parent == "/" {
        return "/" + name
    }
    return parent + "/" + name
}

func isoNormalizePath(_ path: String) -> [String] {
    path
        .split(separator: "/", omittingEmptySubsequences: true)
        .map(String.init)
        .filter { $0 != "." }
}

func isoBaseIdentifierName(_ identifier: String) -> String {
    let base = identifier.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(identifier)
    return isoUppercaseName(String(base))
}
