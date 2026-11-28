//
//  VersionInfoObject.swift
//  MacBox
//
//  Created by Moonif on 1/22/24.
//

import Cocoa

struct VersionInfoObject {
    // 86Box emulator info
    var emulatorUpdateChannel: String?
    var emulatorAutoUrl: URL?
    var emulatorCustomUrl: URL?
    // 86Box ROMs info
    var romsUrls: [URL] = []

    // Determine whether a ROM collection is installed.
    var hasInstalledRoms: Bool {

        #if MACBOX_RELEASE_TEST

        let machines = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(
                "MacBox-ReleaseTest/ROMs-Lab/roms/machines",
                isDirectory: true
            )

        var isDirectory: ObjCBool = false

        return FileManager.default.fileExists(
            atPath: machines.path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue

        #else

        return !romsUrls.isEmpty

        #endif
    }
    // Update objects
    var emulatorUpdateObject: GithubResponseObject?
    var romsUpdateObject: GithubResponseObject?
    var macboxUpdateObject: GithubResponseObject?

    // Shared results from the latest completed update check.
    enum UpdateAvailability: Equatable {
        case notChecked
        case current
        case updateAvailable
        case unavailable(UpdateCheckFailure)
        case notApplicable
    }

    struct UpdateCheckResults {

        var emulator: UpdateAvailability = .notChecked
        var roms: UpdateAvailability = .notChecked
        var assets: UpdateAvailability = .notChecked
        var macbox: UpdateAvailability = .notChecked

        var numberOfUpdates: Int {

            [emulator, roms, assets, macbox]
                .filter { $0 == .updateAvailable }
                .count
        }

        var hasUnavailableChecks: Bool {

            [emulator, roms, assets, macbox].contains {

                switch $0 {

                case .unavailable, .notChecked:
                    return true

                default:
                    return false
                }
            }
        }
    }

    var updateResults = UpdateCheckResults()

    // Detailed Assets result for Version Manager.
    var assetsUpdateStatus: AssetsInstaller.UpdateStatus?

    // Published when a shared update check starts or finishes.
    static let updateCheckDidChange = Notification.Name(
        "MacBox.UpdateCheckDidChange"
    )
}


extension VersionInfoObject {

    // Compare the published release against the installed version.
    // Only a strictly newer published release is an update.
    static func macBoxReleaseComparison(
        installed: String?,
        published: String?
    ) -> ComparisonResult? {

        func components(_ version: String?) -> [UInt64]? {

            guard let version = version else {
                return nil
            }

            let parts = version.split(
                separator: ".",
                omittingEmptySubsequences: false
            )

            guard parts.count == 3 else {
                return nil
            }

            var numbers: [UInt64] = []

            for part in parts {

                guard !part.isEmpty,
                      part.utf8.allSatisfy({
                          $0 >= 48 && $0 <= 57
                      }),
                      let number = UInt64(part) else {
                    return nil
                }

                numbers.append(number)
            }

            return numbers
        }

        guard let local = components(installed),
              let remote = components(published) else {
            return nil
        }

        for index in 0..<3 {

            if remote[index] > local[index] {
                return .orderedDescending
            }

            if remote[index] < local[index] {
                return .orderedAscending
            }
        }

        return .orderedSame
    }
}
