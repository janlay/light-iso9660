import Foundation

public enum ISOError: Error, Equatable {
    case invalidImage
    case unsupportedVolumeDescriptor
    case missingPrimaryVolumeDescriptor
    case invalidVolumeDescriptor
    case invalidDirectoryRecord
    case pathNotFound(String)
    case notADirectory(String)
    case notAFile(String)
    case fileTooLarge
}
