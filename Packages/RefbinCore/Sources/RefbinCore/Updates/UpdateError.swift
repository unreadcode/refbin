import Foundation

public enum UpdateError: LocalizedError, Equatable, Sendable {
    case invalidVersion(String)
    case rateLimited
    case server(status: Int)
    case unreadableResponse
    case noDiskImage
    case downloadFailed(status: Int)
    case checksumUnreadable
    case checksumMismatch(expected: String, actual: String)
    case mountFailed
    case appNotFound
    case wrongBundleIdentifier(String)
    case wrongVersion(expected: String, found: String)
    case invalidSignature
    case differentDeveloper
    case copyFailed
    case cannotReplace(InstallLocationProblem)

    public var errorDescription: String? {
        switch self {
        case let .invalidVersion(version):
            String(localized: "“\(version)” is not a version number.", bundle: .module)
        case .rateLimited:
            String(localized: "GitHub is limiting requests from this network. Try again in an hour.", bundle: .module)
        case let .server(status):
            String(localized: "GitHub answered with an error (HTTP \(status)).", bundle: .module)
        case .unreadableResponse:
            String(localized: "GitHub’s answer could not be read.", bundle: .module)
        case .noDiskImage:
            String(localized: "This release has no disk image for this Mac.", bundle: .module)
        case let .downloadFailed(status):
            String(localized: "The download failed (HTTP \(status)).", bundle: .module)
        case .checksumUnreadable:
            String(localized: "The checksum file of this release could not be read.", bundle: .module)
        case .checksumMismatch:
            String(localized: "The download does not match the checksum published with the release. It may be damaged or tampered with, and was not opened.", bundle: .module)
        case .mountFailed:
            String(localized: "The disk image could not be opened.", bundle: .module)
        case .appNotFound:
            String(localized: "The disk image does not contain Refbin.", bundle: .module)
        case let .wrongBundleIdentifier(identifier):
            String(localized: "The app in the disk image is not Refbin (“\(identifier)”).", bundle: .module)
        case let .wrongVersion(expected, found):
            String(localized: "The disk image contains Refbin \(found), not \(expected).", bundle: .module)
        case .invalidSignature:
            String(localized: "The code signature of the downloaded app is not valid.", bundle: .module)
        case .differentDeveloper:
            String(localized: "The downloaded app is signed by a different developer than this copy of Refbin.", bundle: .module)
        case .copyFailed:
            String(localized: "The new version could not be copied out of the disk image.", bundle: .module)
        case let .cannotReplace(problem):
            problem.message
        }
    }
}

/// Why Refbin cannot replace itself where it is.
public enum InstallLocationProblem: Equatable, Sendable {
    /// macOS runs a quarantined app from a randomized read-only copy (App Translocation).
    case translocated
    /// Running from a disk image or another read-only volume.
    case readOnlyVolume
    /// No write permission to the app or the folder that holds it.
    case notWritable(folder: String)

    public var message: String {
        switch self {
        case .translocated:
            String(localized: "macOS is running Refbin from a temporary read-only location because it was opened straight from the download. Move Refbin to the Applications folder, open it from there, and check again.", bundle: .module)
        case .readOnlyVolume:
            String(localized: "Refbin is running from a disk image or a read-only volume. Drag it to the Applications folder, open it from there, and check again.", bundle: .module)
        case let .notWritable(folder):
            String(localized: "Refbin can’t replace itself in “\(folder)” because you don’t have permission to change that folder. Download the update and drag it to the Applications folder yourself, or ask an administrator.", bundle: .module)
        }
    }
}
