import Foundation

public enum RefbinError: LocalizedError, Sendable {
    case libraryRootMissing(path: String)
    case notALibrary(path: String)
    case folderAlreadyExists(name: String)
    case invalidName(String)
    case virtualFolderHasNoDirectory
    case unsupportedFormat(String)
    case fileNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .libraryRootMissing(path):
            String(localized: "The library folder could not be found at “\(path)”.", bundle: .module)
        case let .notALibrary(path):
            String(localized: "“\(path)” is not a Refbin library.", bundle: .module)
        case let .folderAlreadyExists(name):
            String(localized: "A folder named “\(name)” already exists.", bundle: .module)
        case let .invalidName(name):
            String(localized: "“\(name)” is not a valid name.", bundle: .module)
        case .virtualFolderHasNoDirectory:
            String(localized: "This folder does not correspond to a folder on disk.", bundle: .module)
        case let .unsupportedFormat(name):
            String(localized: "Refbin does not support the format of “\(name)”.", bundle: .module)
        case let .fileNotFound(path):
            String(localized: "No file was found at “\(path)”.", bundle: .module)
        }
    }
}
