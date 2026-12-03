//
//  ViewController.swift
//  MacBox
//
//  Created by Moonif on 4/9/23.
//

import Cocoa
import Network

class MainViewController: NSViewController {

    // IBOutlets
    @IBOutlet weak var vmsTableView: NSTableView!
    @IBOutlet weak var startVMButton: NSButton!
    @IBOutlet weak var vmSettingsButton: NSButton!
    @IBOutlet weak var vmAppVersionPopUpButton: NSPopUpButton!
    @IBOutlet weak var deleteVMButton: NSButton!
    @IBOutlet weak var spinningProgressIndicator: NSProgressIndicator!
    @IBOutlet weak var statusLabel: NSTextField!
    @IBOutlet weak var statusCheckMarkImage: NSImageView!
    @IBOutlet weak var statusXMarkImage: NSImageView!
    @IBOutlet weak var statusExclamationMarkImage: NSImageView!
    @IBOutlet weak var statusArrowImage: NSImageView!
    @IBOutlet weak var statusButton: NSButton!
    @IBOutlet weak var vmNameTextField: NSTextField!
    @IBOutlet var vmDescriptionTextView: NSTextView!

    @IBOutlet weak var vmSpecMachine: NSTextField!
    @IBOutlet weak var vmSpecCPU: NSTextField!
    @IBOutlet weak var vmSpecRAM: NSTextField!
    @IBOutlet weak var vmSpecHDD: NSTextField!
    @IBOutlet weak var vmSpecMachineLogo: NSImageView!

    // Instance
    private(set) static var instance: MainViewController!

    // Variables
    let screensaverManager = ScreensaverManager()
    private let userDefaults = UserDefaults.standard
    private let fileManager = FileManager.default
    #if MACBOX_RELEASE_TEST
        var homeDirURL = URL(fileURLWithPath: "MacBox-ReleaseTest", isDirectory: true, relativeTo: FileManager.default.homeDirectoryForCurrentUser)
    #elseif DEBUG
        var homeDirURL = URL(fileURLWithPath: "MacBox-Dev", isDirectory: true, relativeTo: FileManager.default.homeDirectoryForCurrentUser)
    #else
        var homeDirURL = URL(fileURLWithPath: "MacBox", isDirectory: true, relativeTo: FileManager.default.homeDirectoryForCurrentUser)
    #endif
    var vmList: [VM] = []
    private var currentSelectedVM: Int?
    private var currentRunningVM: [RunningVMProcess] = []
    private var currentVMPrinterPath: String?
    private var currentVMScreenShotsPath: String?
    private var currentVMConfigPath: String?
    private let nameTextFieldMaxLimit: Int = 32

    private struct VMRenameTarget {

        let row: Int
        let path: String
        let name: String?
    }

    private var vmNameEditTarget: VMRenameTarget?
    private let dragDropType = NSPasteboard.PasteboardType(rawValue: "private.table-row")
    // HTTP request default values
    private let httpHeaderAcceptValue = "application/vnd.github+json"
    private let httpHeaderContentTypeValue = "application/json; charset=utf-8"
    // 86Box emulator variables
    private var emulatorAppVer: String = "0"
    private var emulatorBuildVer: String = "0"
    private var emulatorOnlineVer: String = "0"
    // Version info
    var versionInfoObject = VersionInfoObject()
    private var numberOfUpdates: Int {
        versionInfoObject.updateResults.numberOfUpdates
    }

    private(set) var isUpdateCheckRunning = false

    private var isUpdateCheckQueued = false

    private let registeredVersionManagers =
        NSHashTable<VersionManagerViewController>.weakObjects()

    func registerVersionManager(
        _ controller: VersionManagerViewController
    ) {
        registeredVersionManagers.add(controller)
    }

    private var hasActiveComponentInstallation: Bool {

        registeredVersionManagers.allObjects.contains {
            $0.hasActiveComponentInstallation
        }
    }

    // View did load
    override func viewDidLoad() {
        super.viewDidLoad()
        MainViewController.instance = self

        // Set delegates
        vmsTableView.delegate = self
        vmsTableView.dataSource = self
        vmNameTextField.delegate = self
        vmDescriptionTextView.delegate = self
        // Register table view for drag and drop
        vmsTableView.registerForDraggedTypes([dragDropType])

        // Config views
        configView()
        // Set MacBox home directory
        setHomeDir()

        guard recoverStorageAtStartup() else {

            NSApp.terminate(nil)

            return
        }

        guard recoverVMFolderRenameAtStartup() else {

            NSApp.terminate(nil)

            return
        }

        // Initialize MacBox files
        initFiles()
        // Set screensaver & screen sleep preference
        setScreenSaver()
                // Load the user's configured emulator preference.
        setEmulatorDefaultPath()

        // Recover before normal emulator discovery. Production
        // recovery uses the last destination recorded by the updater.
        #if MACBOX_RELEASE_TEST
        recoverInterrupted86BoxIfNeeded(
            installedAppURL: homeDirURL.appendingPathComponent(
                "86Box.app",
                isDirectory: true
            )
        )
        #elseif !DEBUG
        if let recordedPath = UserDefaults.standard.string(
            forKey: "MacBoxManaged86BoxPath"
        ), recordedPath.hasPrefix("/") {

            let recordedURL = URL(
                fileURLWithPath: recordedPath,
                isDirectory: true
            ).standardizedFileURL

            if recordedURL.lastPathComponent == "86Box.app" {
                recoverInterrupted86BoxIfNeeded(
                    installedAppURL: recordedURL
                )
            } else {
                NSLog("MacBox: Invalid recorded recovery destination.")
            }
        }
        #endif

        // Check for 86Box version and updates.
        setEmulatorUpdateChannel()
        checkFor86Box()
        checkForRoms()
    }

    // View will appear
    override func viewWillAppear() {
        // Set the Start VM button dynamic width based on localized title
        let startVMWidth = startVMButton.frame.width + 14
        startVMButton.translatesAutoresizingMaskIntoConstraints = false
        startVMButton.widthAnchor.constraint(equalToConstant: startVMWidth).isActive = true
        // Set the app's appearance
        setAppearance()
    }

    // Set the app's appearance
    private func setAppearance() {
        if let appAppearance = userDefaults.string(forKey: "appAppearance") {
            switch appAppearance {
            case "aqua":
                NSApp.appearance = NSAppearance(named: .aqua)
            case "darkAqua":
                NSApp.appearance = NSAppearance(named: .darkAqua)
            default:
                break
            }
        }
    }

    // Set screensaver & screen sleep preference
    private func setScreenSaver() {
        let disableScreensaver = userDefaults.bool(forKey: "disableScreensaver")

        if disableScreensaver == true {
            screensaverManager.disableScreensaver()
        }
    }

        #if !DEBUG
        private func recoverInterrupted86BoxIfNeeded(
            installedAppURL: URL
        ) {
            let fm = FileManager.default

            let installed = installedAppURL.standardizedFileURL
            let root = installed.deletingLastPathComponent()
            let prefix = ".MacBox-86Box-previous-"

            guard installed.isFileURL,
                  installed.lastPathComponent == "86Box.app" else {
                NSLog("MacBox: Invalid recovery destination.")
                return
            }

            guard root.path == root.resolvingSymlinksInPath().path,
                let names = try? fm.contentsOfDirectory(
                    atPath: root.path
                ) else {
                NSLog("MacBoxReleaseTest: Unsafe recovery directory.")
                return
            }

            let parkedNames = names.filter {
                $0.hasPrefix(prefix) && $0.hasSuffix(".app")
            }

            let incomingNames = names.filter {
                $0.hasPrefix(".MacBox-86Box-incoming-") &&
                $0.hasSuffix(".app")
            }

            // An unfinished incoming application needs review.
            // Do not automatically delete it or alter the
            // installed emulator.
            if !incomingNames.isEmpty {
                let incomingPrefix = ".MacBox-86Box-incoming-"
                var eligibleFolder: URL?
                var folderWasEmpty = false

                // Review one staging directory per recovery operation.
                // Sorting ensures the same directory is selected each time.
                let orderedIncomingNames = incomingNames.sorted()

                if parkedNames.isEmpty,
                   let name = orderedIncomingNames.first {
                    let identifier = String(
                        name.dropFirst(incomingPrefix.count).dropLast(4)
                    )
                    let folder = root.appendingPathComponent(
                        name, isDirectory: true
                    )

                    if UUID(uuidString: identifier) != nil,
                       folder.path == folder.resolvingSymlinksInPath().path,
                       let attributes = try? fm.attributesOfItem(
                           atPath: folder.path
                       ),
                       attributes[.type] as? FileAttributeType == .typeDirectory,
                       let contents = try? fm.contentsOfDirectory(
                           atPath: folder.path
                       ),
                       installed.path == installed.resolvingSymlinksInPath().path,
                       let bundle = Bundle(url: installed),
                       bundle.bundleIdentifier == "net.86Box.86Box" {
                        eligibleFolder = folder
                        folderWasEmpty = contents.isEmpty
                    }
                }

                let selectedFolder = eligibleFolder
                let wasEmpty = folderWasEmpty

                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "Incomplete 86Box installation detected"
                    let targetName = selectedFolder?.lastPathComponent
                        ?? "Unavailable"

                    alert.informativeText = """
                    MacBox found \(incomingNames.count) unfinished staging item(s).

                    Selected for review:
                    \(targetName)

                    Only the selected folder will be processed. All other staging items will remain unchanged.

                    Empty folders can be removed. Nonempty folders can be moved into recovery quarantine without deleting their contents.

                    Further updates remain blocked until all interrupted transactions are resolved.
                    """

                    if selectedFolder != nil {
                        alert.addButton(
                            withTitle: wasEmpty
                                ? "Remove empty staging folder"
                                : "Move to recovery quarantine"
                        )
                    }
                    alert.addButton(withTitle: "Leave unchanged")

                    let response = alert.runModal()

                    guard response == .alertFirstButtonReturn,
                          let folder = selectedFolder else {
                        return
                    }

                    func recoveryError(_ message: String) -> NSError {
                        NSError(
                            domain: "MacBoxReleaseTest.Recovery",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: message]
                        )
                    }

                    do {
                        guard root.path == root.resolvingSymlinksInPath().path,
                              folder.path == folder.resolvingSymlinksInPath().path,
                              let attributes = try? fm.attributesOfItem(
                                atPath: folder.path
                              ),
                              attributes[.type] as? FileAttributeType == .typeDirectory,
                              installed.path == installed.resolvingSymlinksInPath().path,
                              let bundle = Bundle(url: installed),
                              bundle.bundleIdentifier == "net.86Box.86Box" else {
                            throw recoveryError("Filesystem safety check failed.")
                        }

                        let currentNames = try fm.contentsOfDirectory(
                            atPath: root.path
                        )

                        let currentIncoming = currentNames.filter {
                            $0.hasPrefix(incomingPrefix) && $0.hasSuffix(".app")
                        }
                        let currentParked = currentNames.filter {
                            $0.hasPrefix(".MacBox-86Box-previous-") &&
                            $0.hasSuffix(".app")
                        }

                        guard currentIncoming.sorted() == orderedIncomingNames,
                            currentIncoming.contains(folder.lastPathComponent),
                            currentParked.isEmpty else {
                            throw recoveryError(
                                "Transaction state changed. No cleanup performed."
                            )
                        }

                        let contents = try fm.contentsOfDirectory(
                            atPath: folder.path
                        )

                        guard contents.isEmpty == wasEmpty else {
                            throw recoveryError(
                                "Staging folder contents changed. No cleanup performed."
                            )
                        }

                        let result: String

                        if wasEmpty {
                            let process = Process()
                            process.executableURL = URL(
                                fileURLWithPath: "/bin/rmdir"
                            )
                            process.arguments = [folder.path]

                            try process.run()
                            process.waitUntilExit()

                            guard process.terminationStatus == 0 else {
                                throw recoveryError(
                                    "The empty staging folder could not be removed."
                                )
                            }

                            result = "The empty staging folder was removed."
                        } else {
                            let quarantine = root.appendingPathComponent(
                                "86Box-recovery-quarantine",
                                isDirectory: true
                            )

                            if !fm.fileExists(atPath: quarantine.path) {
                                guard (try? fm.destinationOfSymbolicLink(
                                    atPath: quarantine.path
                                )) == nil else {
                                    throw recoveryError(
                                        "Quarantine destination is a symbolic link."
                                    )
                                }
                                try fm.createDirectory(
                                    at: quarantine,
                                    withIntermediateDirectories: false
                                )
                            }

                            guard quarantine.path ==
                                    quarantine.resolvingSymlinksInPath().path,
                                  let quarantineAttributes =
                                    try? fm.attributesOfItem(
                                        atPath: quarantine.path
                                    ),
                                  quarantineAttributes[.type] as?
                                    FileAttributeType == .typeDirectory else {
                                throw recoveryError(
                                    "Quarantine directory is unsafe."
                                )
                            }

                            let destination = quarantine.appendingPathComponent(
                                folder.lastPathComponent,
                                isDirectory: true
                            )

                            guard !fm.fileExists(atPath: destination.path),
                                  (try? fm.destinationOfSymbolicLink(
                                    atPath: destination.path
                                  )) == nil else {
                                throw recoveryError(
                                    "A quarantine item already exists at that path."
                                )
                            }

                            try fm.moveItem(at: folder, to: destination)

                            guard fm.fileExists(atPath: destination.path),
                                  !fm.fileExists(atPath: folder.path) else {
                                throw recoveryError(
                                    "Quarantine move requires manual verification."
                                )
                            }

                            result = """
                            The staging folder was moved into recovery quarantine.

                            Its contents have been preserved at:

                            \(destination.path)
                            """
                        }

                        let success = NSAlert()
                        success.alertStyle = .informational
                        success.messageText = "Staging recovery completed"
                        success.informativeText = result + """



                        The installed emulator was not modified.
                        """
                        success.addButton(withTitle: "OK")
                        success.runModal()

                    } catch {
                        let failure = NSAlert()
                        failure.alertStyle = .warning
                        failure.messageText = "Staging recovery failed"
                        failure.informativeText = error.localizedDescription
                        failure.addButton(withTitle: "OK")
                        failure.runModal()
                    }
                }

                return
            }

            // Also check the installed application when there is no
            // interrupted transaction to recover.
            if parkedNames.isEmpty {
                let installedExists =
                    fm.fileExists(atPath: installed.path) ||
                    (try? fm.destinationOfSymbolicLink(
                        atPath: installed.path
                    )) != nil

                if installedExists {
                    func installedIsValid() -> Bool {
                        guard installed.path ==
                                installed.resolvingSymlinksInPath().path,
                              let attributes = try? fm.attributesOfItem(
                                atPath: installed.path
                              ),
                              attributes[.type] as? FileAttributeType ==
                                .typeDirectory,
                              let bundle = Bundle(url: installed),
                              bundle.bundleIdentifier == "net.86Box.86Box",
                              let version = bundle.infoDictionary?[
                                "CFBundleVersion"
                              ] as? String,
                              !version.isEmpty else {
                            return false
                        }

                        let executable = installed.appendingPathComponent(
                            "Contents/MacOS/86Box"
                        )

                        for (tool, arguments) in [
                            (
                                "/usr/bin/codesign",
                                ["--verify", "--deep", "--strict", installed.path]
                            ),
                            (
                                "/usr/bin/lipo",
                                ["-verify_arch", "arm64", executable.path]
                            )
                        ] {
                            let process = Process()
                            process.executableURL = URL(
                                fileURLWithPath: tool
                            )
                            process.arguments = arguments

                            do {
                                try process.run()
                                process.waitUntilExit()

                                guard process.terminationStatus == 0 else {
                                    return false
                                }
                            } catch {
                                return false
                            }
                        }

                        return true
                    }

                    if !installedIsValid() {
                        NSLog(
                            "MacBoxReleaseTest: Installed 86Box failed verification."
                        )

                        DispatchQueue.main.async {
                            let alert = NSAlert()
                            alert.alertStyle = .critical
                            alert.messageText =
                                "Installed 86Box application is damaged"

                            alert.informativeText = """
                            The installed 86Box application failed integrity or compatibility verification.

                            \(installed.path)

                            No previous application is parked for automatic recovery.

                            MacBox has not modified or removed any files.

                            Do not launch or update this emulator until its installation has been reviewed.
                            """

                            alert.addButton(withTitle: "Leave unchanged")
                            alert.runModal()
                        }
                    }
                }

                return
            }

            // Check whether the installed application exists after
            // validating the parked previous version below.

            guard parkedNames.count == 1 else {
                NSLog("MacBoxReleaseTest: Ambiguous recovery candidates.")
                return
            }

            let name = parkedNames[0]
            let identifier = String(
                name.dropFirst(prefix.count).dropLast(4)
            )

            guard UUID(uuidString: identifier) != nil else {
                NSLog("MacBoxReleaseTest: Invalid transaction identifier.")
                return
            }

            let parked = root.appendingPathComponent(name)

            func verifiedVersion(_ app: URL) -> String? {
                return (try? EmulatorIntegrity.verify(app))?.bundleVersion
            }

            guard let originalVersion = verifiedVersion(parked) else {
                NSLog("MacBoxReleaseTest: Parked emulator verification failed.")

                let expectedInstalledVersion = verifiedVersion(installed)

                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText =
                        "Damaged previous 86Box installation detected"

                    let installedStatus = expectedInstalledVersion != nil
                        ? "The installed emulator passed verification."
                        : "The installed emulator is missing or could not be verified."

                    alert.informativeText = """
                    An interrupted update left a previous 86Box application that failed verification.

                    \(parked.path)

                    \(installedStatus)

                    The damaged application will not be restored or deleted automatically.

                    If the installed emulator is valid, the damaged copy can be moved to recovery quarantine.

                    Updates remain blocked until this interrupted transaction is resolved.
                    """

                    if expectedInstalledVersion != nil {
                        alert.addButton(
                            withTitle: "Move damaged copy to quarantine"
                        )
                    }
                    alert.addButton(withTitle: "Leave unchanged")

                    let response = alert.runModal()

                    guard response == .alertFirstButtonReturn,
                          let expectedVersion = expectedInstalledVersion else {
                        return
                    }

                    func recoveryError(_ message: String) -> NSError {
                        NSError(
                            domain: "MacBoxReleaseTest.Recovery",
                            code: 1,
                            userInfo: [
                                NSLocalizedDescriptionKey: message
                            ]
                        )
                    }

                    do {
                        // Recheck both applications and the transaction
                        // state before moving any files.
                        guard root.path ==
                                root.resolvingSymlinksInPath().path,
                              parked.path ==
                                parked.resolvingSymlinksInPath().path,
                              let attributes = try? fm.attributesOfItem(
                                atPath: parked.path
                              ),
                              attributes[.type] as? FileAttributeType ==
                                .typeDirectory,
                              verifiedVersion(installed) == expectedVersion,
                              verifiedVersion(parked) == nil else {
                            throw recoveryError(
                                "Application verification or filesystem state changed."
                            )
                        }

                        let currentNames = try fm.contentsOfDirectory(
                            atPath: root.path
                        )

                        let currentParked = currentNames.filter {
                            $0.hasPrefix(prefix) && $0.hasSuffix(".app")
                        }
                        let currentIncoming = currentNames.filter {
                            $0.hasPrefix(".MacBox-86Box-incoming-") &&
                            $0.hasSuffix(".app")
                        }

                        guard currentParked == [name],
                              currentIncoming.isEmpty else {
                            throw recoveryError(
                                "Transaction state changed. No recovery performed."
                            )
                        }

                        let quarantine = root.appendingPathComponent(
                            "86Box-recovery-quarantine",
                            isDirectory: true
                        )

                        // The quarantine must be an ordinary directory,
                        // never a symbolic link.
                        if !fm.fileExists(atPath: quarantine.path) {
                            guard (try? fm.destinationOfSymbolicLink(
                                atPath: quarantine.path
                            )) == nil else {
                                throw recoveryError(
                                    "Quarantine path is a symbolic link."
                                )
                            }
                            try fm.createDirectory(
                                at: quarantine,
                                withIntermediateDirectories: false
                            )
                        }

                        guard quarantine.path ==
                                quarantine.resolvingSymlinksInPath().path,
                              let quarantineAttributes =
                                try? fm.attributesOfItem(
                                    atPath: quarantine.path
                                ),
                              quarantineAttributes[.type] as?
                                FileAttributeType == .typeDirectory else {
                            throw recoveryError(
                                "Quarantine directory is unsafe."
                            )
                        }

                        let destination = quarantine.appendingPathComponent(
                            name,
                            isDirectory: true
                        )

                        guard !fm.fileExists(atPath: destination.path),
                              (try? fm.destinationOfSymbolicLink(
                                atPath: destination.path
                              )) == nil else {
                            throw recoveryError(
                                "A quarantine item already exists at this path."
                            )
                        }

                        // Move, never recursively delete.
                        try fm.moveItem(at: parked, to: destination)

                        guard fm.fileExists(atPath: destination.path),
                              !fm.fileExists(atPath: parked.path) else {
                            throw recoveryError(
                                "The move requires manual verification."
                            )
                        }

                        let success = NSAlert()
                        success.alertStyle = .informational
                        success.messageText =
                            "Damaged 86Box application quarantined"
                        success.informativeText = """
                        The damaged previous emulator has been moved to:

                        \(destination.path)

                        Its contents have been preserved.

                        The installed emulator was not modified.
                        """
                        success.addButton(withTitle: "OK")
                        success.runModal()

                    } catch {
                        let failure = NSAlert()
                        failure.alertStyle = .warning
                        failure.messageText =
                            "Recovery could not be completed"
                        failure.informativeText = """
                        \(error.localizedDescription)

                        Review the recovery directories before trying again.
                        """
                        failure.addButton(withTitle: "OK")
                        failure.runModal()
                    }
                }

                return
            }

            // An installed application may already be present if MacBox
            // crashed after replacement but before cleanup.
            let destinationOccupied =
                fm.fileExists(atPath: installed.path) ||
                (try? fm.destinationOfSymbolicLink(
                    atPath: installed.path
                )) != nil

            if destinationOccupied {
                let installedVersion = verifiedVersion(installed)
                let message: String

                if let installedVersion = installedVersion {
                    let isNewer = installedVersion.compare(
                        originalVersion,
                        options: .numeric
                    ) == .orderedDescending

                    if isNewer {
                        message = """
                        An interrupted 86Box update was detected.

                        Installed version: \(installedVersion)
                        Previous version: \(originalVersion)

                        Both applications passed verification.

                        The installed application has been preserved.
                        The previous application has also been retained.

                        No files have been changed.

                        Further updates remain blocked until the
                        interrupted transaction has been reviewed.
                        """
                    } else {
                        message = """
                        An interrupted 86Box update was detected.

                        Installed version: \(installedVersion)
                        Parked version: \(originalVersion)

                        Both applications passed verification, but
                        their version order is unexpected.

                        No files have been changed.
                        Manual review is required.
                        """
                    }
                } else {
                    message = """
                    An interrupted 86Box update was detected.

                    The installed application could not be verified.
                    The parked previous version passed verification.

                    Neither application has been modified.

                    Manual recovery is required.
                    """
                }

                NSLog("MacBoxReleaseTest: %@", message)

                // Recover a damaged existing installation only
                // when a verified previous application is available.
                if installedVersion == nil &&
                   fm.fileExists(atPath: installed.path) {
                    DispatchQueue.main.async {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText =
                            "Damaged 86Box installation detected"

                        alert.informativeText = """
                        The installed 86Box application failed verification.

                        The parked build \(originalVersion) passed verification.

                        MacBox can preserve the damaged application in quarantine and restore the verified previous version.

                        The damaged application will be preserved in quarantine before restoration.
                        """

                        alert.addButton(
                            withTitle: "Quarantine damaged copy and restore previous"
                        )
                        alert.addButton(withTitle: "Leave unchanged")

                        guard alert.runModal() ==
                                .alertFirstButtonReturn else {
                            return
                        }

                        func recoveryError(_ message: String) -> NSError {
                            NSError(
                                domain: "MacBoxReleaseTest.Recovery",
                                code: 1,
                                userInfo: [
                                    NSLocalizedDescriptionKey: message
                                ]
                            )
                        }

                        do {
                            // Recheck every critical condition after
                            // the user confirms the operation.
                            guard root.path ==
                                    root.resolvingSymlinksInPath().path,
                                  installed.path ==
                                    installed.resolvingSymlinksInPath().path,
                                  parked.path ==
                                    parked.resolvingSymlinksInPath().path,
                                  let installedAttributes =
                                    try? fm.attributesOfItem(
                                        atPath: installed.path
                                    ),
                                  installedAttributes[.type] as?
                                    FileAttributeType == .typeDirectory,
                                  let parkedAttributes =
                                    try? fm.attributesOfItem(
                                        atPath: parked.path
                                    ),
                                  parkedAttributes[.type] as?
                                    FileAttributeType == .typeDirectory,
                                  verifiedVersion(installed) == nil,
                                  verifiedVersion(parked) == originalVersion else {
                                throw recoveryError(
                                    "Recovery preflight failed. No files moved."
                                )
                            }

                            let currentNames = try fm.contentsOfDirectory(
                                atPath: root.path
                            )

                            let currentParked = currentNames.filter {
                                $0.hasPrefix(prefix) &&
                                $0.hasSuffix(".app")
                            }

                            let currentIncoming = currentNames.filter {
                                $0.hasPrefix(".MacBox-86Box-incoming-") &&
                                $0.hasSuffix(".app")
                            }

                            guard currentParked == [name],
                                  currentIncoming.isEmpty else {
                                throw recoveryError(
                                    "Transaction state changed. No files moved."
                                )
                            }

                            let quarantine = root.appendingPathComponent(
                                "86Box-recovery-quarantine",
                                isDirectory: true
                            )

                            if !fm.fileExists(atPath: quarantine.path) {
                                guard (try? fm.destinationOfSymbolicLink(
                                    atPath: quarantine.path
                                )) == nil else {
                                    throw recoveryError(
                                        "Quarantine path is a symbolic link."
                                    )
                                }

                                try fm.createDirectory(
                                    at: quarantine,
                                    withIntermediateDirectories: false
                                )
                            }

                            guard quarantine.path ==
                                    quarantine.resolvingSymlinksInPath().path,
                                  let attributes =
                                    try? fm.attributesOfItem(
                                        atPath: quarantine.path
                                    ),
                                  attributes[.type] as?
                                    FileAttributeType == .typeDirectory else {
                                throw recoveryError(
                                    "Quarantine directory is unsafe."
                                )
                            }

                            let destination = quarantine
                                .appendingPathComponent(
                                    "86Box-damaged-installed-\(UUID().uuidString).app",
                                    isDirectory: true
                                )

                            guard !fm.fileExists(atPath: destination.path),
                                  (try? fm.destinationOfSymbolicLink(
                                    atPath: destination.path
                                  )) == nil else {
                                throw recoveryError(
                                    "Quarantine destination already exists."
                                )
                            }

                            // Preserve the damaged application.
                            // Never recursively delete its contents.
                            try fm.moveItem(
                                at: installed,
                                to: destination
                            )

                            guard fm.fileExists(atPath: destination.path),
                                  !fm.fileExists(atPath: installed.path),
                                  verifiedVersion(parked) ==
                                    originalVersion else {
                                throw recoveryError(
                                    "Damaged application quarantined, but " +
                                    "restoration requires manual review."
                                )
                            }

                            // Restore the independently verified
                            // previous application.
                            try fm.moveItem(
                                at: parked,
                                to: installed
                            )

                            guard verifiedVersion(installed) ==
                                    originalVersion,
                                  !fm.fileExists(atPath: parked.path) else {
                                throw recoveryError(
                                    "Restoration requires manual verification."
                                )
                            }

                            let success = NSAlert()
                            success.alertStyle = .informational
                            success.messageText =
                                "86Box recovery completed"
                            success.informativeText = """
                            Restored version: \(originalVersion)

                            The damaged application has been preserved at:

                            \(destination.path)

                            The damaged application has been preserved in quarantine.
                            """
                            success.addButton(withTitle: "OK")
                            success.runModal()

                        } catch {
                            let failure = NSAlert()
                            failure.alertStyle = .critical
                            failure.messageText =
                                "Recovery requires manual review"
                            failure.informativeText = """
                            \(error.localizedDescription)

                            No files will be automatically deleted or overwritten.

                            Inspect the recovery directories before attempting recovery again.
                            """
                            failure.addButton(withTitle: "OK")
                            failure.runModal()
                        }
                    }

                    return
                }


                let canArchive = verifiedVersion(installed).map {
                    $0.compare(
                        originalVersion,
                        options: .numeric
                    ) == .orderedDescending
                } ?? false

                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText =
                        "Interrupted 86Box update detected"
                    alert.informativeText = message

                    if canArchive {
                        alert.addButton(
                            withTitle: "Keep installed and archive previous"
                        )
                        alert.addButton(withTitle: "Leave unchanged")
                    } else {
                        alert.addButton(withTitle: "OK")
                    }

                    let response = alert.runModal()

                    guard canArchive,
                          response == .alertFirstButtonReturn else {
                        return
                    }

                    do {
                        func recoveryError(_ text: String) -> NSError {
                            NSError(
                                domain: "MacBoxReleaseTest.Recovery",
                                code: 1,
                                userInfo: [
                                    NSLocalizedDescriptionKey: text
                                ]
                            )
                        }

                        // Revalidate both applications immediately
                        // before making any filesystem changes.
                        guard let current = verifiedVersion(installed),
                              current.compare(
                                originalVersion,
                                options: .numeric
                              ) == .orderedDescending,
                              verifiedVersion(parked) == originalVersion else {
                            throw recoveryError(
                                "Application verification changed. " +
                                "No recovery files have been removed."
                            )
                        }

                        let names = try fm.contentsOfDirectory(
                            atPath: root.path
                        )

                        let parkedNames = names.filter {
                            $0.hasPrefix(prefix) &&
                            $0.hasSuffix(".app")
                        }

                        let incomingNames = names.filter {
                            $0.hasPrefix(".MacBox-86Box-incoming-") &&
                            $0.hasSuffix(".app")
                        }

                        guard parkedNames.count == 1,
                              parkedNames[0] == name,
                              incomingNames.isEmpty else {
                            throw recoveryError(
                                "Additional transaction files were found. " +
                                "Manual review is required."
                            )
                        }

                        let backups = root.appendingPathComponent(
                            "86Box-backups",
                            isDirectory: true
                        )

                        // The backup directory must already exist
                        // and must not redirect through a symlink.
                        guard backups.standardizedFileURL.path ==
                                backups.resolvingSymlinksInPath()
                                    .standardizedFileURL.path,
                              let attributes = try? fm.attributesOfItem(
                                atPath: backups.path
                              ),
                              attributes[.type] as? FileAttributeType ==
                                .typeDirectory else {
                            throw recoveryError(
                                "The backup directory is missing or unsafe."
                            )
                        }

                        // Use a distinct name so existing automatic
                        // backups are never overwritten.
                        let archive = backups.appendingPathComponent(
                            "86Box-recovered-\(identifier).app",
                            isDirectory: true
                        )

                        guard !fm.fileExists(atPath: archive.path),
                              (try? fm.destinationOfSymbolicLink(
                                atPath: archive.path
                              )) == nil else {
                            throw recoveryError(
                                "The recovery archive already exists."
                            )
                        }

                        // Preserve the parked application before
                        // removing anything from its original location.
                        try fm.copyItem(at: parked, to: archive)

                        guard verifiedVersion(archive) ==
                                originalVersion else {
                            throw recoveryError(
                                "The archived application failed verification. " +
                                "The parked application has been preserved."
                            )
                        }

                        // The backup is verified. Remove the parked copy
                        // to resolve the interrupted transaction.
                        try fm.removeItem(at: parked)

                        NSLog(
                            "MacBoxReleaseTest: Previous 86Box archived at %@",
                            archive.path
                        )

                        let success = NSAlert()
                        success.alertStyle = .informational
                        success.messageText =
                            "86Box recovery completed"
                        success.informativeText = """
                        Installed version: \(current)
                        Archived version: \(originalVersion)

                        The previous emulator has been safely archived at:

                        \(archive.path)

                        Future updates are no longer blocked by this interrupted transaction.
                        """
                        success.addButton(withTitle: "OK")
                        success.runModal()

                    } catch {
                        NSLog(
                            "MacBoxReleaseTest: Recovery failed: %@",
                            error.localizedDescription
                        )

                        let failure = NSAlert()
                        failure.alertStyle = .critical
                        failure.messageText =
                            "86Box recovery could not be completed"
                        failure.informativeText = """
                        \(error.localizedDescription)

                        The recovery process has not deliberately
                        removed an unverified application.

                        Please review the installation and backup
                        directories before trying again.
                        """
                        failure.addButton(withTitle: "OK")
                        failure.runModal()
                    }
                }

                return
            }

            // The normal installation is missing.
            // Restore the verified parked application.
            do {
                try fm.moveItem(at: parked, to: installed)

                guard verifiedVersion(installed) == originalVersion else {
                    // Attempt to return the application to its parked path.
                    try fm.moveItem(at: installed, to: parked)
                    NSLog("MacBoxReleaseTest: Restoration verification failed.")
                    return
                }

                NSLog(
                    "MacBoxReleaseTest: Recovered 86Box version %@",
                    originalVersion
                )
            } catch {
                NSLog(
                    "MacBoxReleaseTest: Automatic recovery failed: %@",
                    error.localizedDescription
                )
            }
        }
        #endif

        // Set 86Box default path
        private func setEmulatorDefaultPath() {

        #if MACBOX_RELEASE_TEST
        versionInfoObject.emulatorCustomUrl = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("MacBox-ReleaseTest/86Box.app")
        return
        #endif
        if let defaultPath = userDefaults.string(forKey: "emulatorDefaultPath") {
            if defaultPath != "auto" {
                if #available(macOS 13.0, *) {
                    versionInfoObject.emulatorCustomUrl = URL(filePath: defaultPath)
                } else {
                    // Fallback on earlier versions
                    versionInfoObject.emulatorCustomUrl = URL(fileURLWithPath: defaultPath)
                }
            }
        }
    }

    // Set 86Box update channel
    private func setEmulatorUpdateChannel() {
        if let updateChannel = userDefaults.string(forKey: "emulatorUpdateChannel") {
            versionInfoObject.emulatorUpdateChannel = updateChannel
        }
    }

    // Config views initial properties
    private func configView() {
        spinningProgressIndicator.startAnimation(self)
        statusLabel.stringValue = ""
        statusCheckMarkImage.isHidden = true
        statusXMarkImage.isHidden = true
        statusExclamationMarkImage.isHidden = true
        statusArrowImage.isHidden = true
        statusButton.isEnabled = false
        resetVmInfoView()

        // Add right-click actions for table view cells
        let menu = NSMenu()
        menu.delegate = self
        vmsTableView.menu = menu

        // Add double click for table view cells
        vmsTableView.doubleAction = #selector(tableViewDoubleClickAction(_:))
    }

    // Resets VMInfoView to initial values
    private func resetVmInfoView() {
        startVMButton.isEnabled = false
        vmAppVersionPopUpButton.isEnabled = false
        vmSettingsButton.isEnabled = false
        deleteVMButton.isEnabled = false
        vmNameTextField.stringValue = "-"
        vmDescriptionTextView.string = ""

        // Specs text
        vmSpecMachine.stringValue = "-"
        vmSpecCPU.stringValue = "-"
        vmSpecRAM.stringValue = "-"
        vmSpecHDD.stringValue = "-"
        vmSpecMachineLogo.image = nil
    }

    // Set MacBox home directory path
    private func setHomeDir() {

        #if MACBOX_STORAGE_UI_TEST

        homeDirURL = defaultStorageURL

        #elseif MACBOX_RELEASE_TEST
        homeDirURL = URL(
            fileURLWithPath: "MacBox-ReleaseTest",
            isDirectory: true,
            relativeTo: fileManager.homeDirectoryForCurrentUser
        )
        #elseif DEBUG
        // Development builds must always use isolated storage.
        homeDirURL = URL(
            fileURLWithPath: "MacBox-Dev",
            isDirectory: true,
            relativeTo: fileManager.homeDirectoryForCurrentUser
        )
        #else
        if let homeDirPath = userDefaults.string(forKey: "homeDirPath") {
            if #available(macOS 13.0, *) {
                homeDirURL = URL(filePath: homeDirPath)
            } else {
                homeDirURL = URL(fileURLWithPath: homeDirPath)
            }
        }
        #endif
    }

    // Initialize MacBox directory and config files
    private func initFiles() {
        // Create the MacBox directory at the User's Home directory
        do{
            try fileManager.createDirectory(atPath: homeDirURL.path, withIntermediateDirectories: true)
        } catch {
            print("Error: \(error.localizedDescription)")
        }

        // Initialize the config file
        initConfigFile()
    }

    // Initialize MacBox config file
    private func initConfigFile() {
        var configFileURL = homeDirURL
        if #available(macOS 13.0, *) {
            configFileURL = configFileURL.appending(component: "Config")
        } else {
            // Fallback on earlier versions
            configFileURL = configFileURL.appendingPathComponent("Config")
        }
        if !fileManager.fileExists(atPath: configFileURL.path) {
            writeConfigFile()
        }
        else {
            readConfigFile()
        }

        // Restore last selected vm
        let lastSelectedVM = userDefaults.integer(forKey: "lastSelectedVM")
        if lastSelectedVM >= 0 && lastSelectedVM < vmList.count {
            let indexSet = IndexSet(integer: lastSelectedVM)
            vmsTableView.selectRowIndexes(indexSet, byExtendingSelection: false)
            vmsTableView.scrollRowToVisible(lastSelectedVM)
            selectTableRow(row: lastSelectedVM)
        }
    }

    private func persistVMList(_ candidate: [VM]) throws {

    guard !vmFolderRecoveryRequired else {

        throw vmManagementFailure(
            "VM configuration changes are blocked until folder rename recovery is complete."
        )
    }

    let configFileURL = homeDirURL.appendingPathComponent(
        "Config"
    )

        let data = try JSONEncoder().encode(candidate)

        try data.write(
            to: configFileURL,
            options: .atomic
        )
    }

    // Write the MacBox config file
    private func writeConfigFile() {

        do {

            try persistVMList(vmList)

        } catch {

            NSLog(
                "MacBox: Unable to save VM configuration: %@",
                error.localizedDescription
            )
        }
    }

    // Read from the MacBox config file
    private func readConfigFile() {
        var configFileURL: URL?
        if #available(macOS 13.0, *) {
            configFileURL = homeDirURL.appending(component: "Config")
        } else {
            // Fallback on earlier versions
            configFileURL = homeDirURL.appendingPathComponent("Config")
        }

        // Decode JSON data and add it to the vmList
        do {
            let jsonData = try Data(contentsOf: configFileURL ?? URL(fileURLWithPath: ""))
            let jsonDecoder = JSONDecoder()
            let vms = try jsonDecoder.decode([VM].self, from: jsonData)

            for vm in vms {
                addVM(vm: vm)
            }
        } catch {
            print("Error: \(error.localizedDescription)")
        }
    }

    // Update the config file for custom HomeDir path

    // MARK: Safe VM storage relocation

    private struct StorageSelection: Codable {
        let path: String
        let useDefault: Bool
    }

    private var storageRecoveryRequired = false

    private(set) var storageRelocationInProgress = false

    var storagePreferenceKey: String {

        #if MACBOX_STORAGE_UI_TEST
        return "MacBoxStorageUITestPath"
        #else
        return "homeDirPath"
        #endif
    }

    var defaultStorageURL: URL {

        #if MACBOX_STORAGE_UI_TEST

        let folder =
            "MacBox-ReleaseTest/StorageRelocation-UI-Lab/Default"

        #elseif MACBOX_RELEASE_TEST

        let folder = "MacBox-ReleaseTest"

        #elseif DEBUG

        let folder = "MacBox-Dev"

        #else

        let folder = "MacBox"

        #endif

        return fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(
                folder,
                isDirectory: true
            ).standardizedFileURL
    }

    private func storageFailure(
        _ message: String
    ) -> NSError {

        NSError(
            domain: "MacBox.StorageRelocation",
            code: 6,
            userInfo: [
                NSLocalizedDescriptionKey: message
            ]
        )
    }

    private func storageStateDirectory() throws -> URL {

        let directory: URL

        #if MACBOX_STORAGE_UI_TEST

        directory = defaultStorageURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                "State",
                isDirectory: true
            )

        #else

        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        directory = support.appendingPathComponent(
            "io.github.settloe99.MacBox/StorageRelocation",
            isDirectory: true
        ).standardizedFileURL

        #endif

        guard directory.path ==
                directory.resolvingSymlinksInPath().path else {

            throw storageFailure(
                "Unsafe storage relocation state directory."
            )
        }

        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        guard directory.path ==
                directory.resolvingSymlinksInPath().path else {

            throw storageFailure(
                "Unsafe storage relocation state directory."
            )
        }

        return directory
    }

    private func validateStorageUITestPath(
        _ url: URL
    ) throws {

        #if MACBOX_STORAGE_UI_TEST

        let root = defaultStorageURL
            .deletingLastPathComponent()

        let allowed = [
            root.appendingPathComponent("Default").path,
            root.appendingPathComponent("Custom").path
        ]

        guard allowed.contains(
            url.standardizedFileURL.path
        ),
              url.path ==
                url.resolvingSymlinksInPath().path else {

            throw storageFailure(
                "Storage test blocked outside its laboratory."
            )
        }

        #endif
    }

    private func recoverStorageAtStartup() -> Bool {

        #if (DEBUG || MACBOX_RELEASE_TEST) && !MACBOX_STORAGE_UI_TEST

        return true

        #else

        do {

            let state = try storageStateDirectory()

            let selectionURL = state
                .appendingPathComponent("Selection.json")

            let pendingURL = state
                .appendingPathComponent("Pending.json")

            if fileManager.fileExists(
                atPath: selectionURL.path
            ) {

                guard selectionURL.path ==
                        selectionURL.resolvingSymlinksInPath().path,
                      let attributes = try? fileManager.attributesOfItem(
                        atPath: selectionURL.path
                      ),
                      attributes[.type] as? FileAttributeType ==
                        .typeRegular else {

                    throw storageFailure(
                        "Unsafe saved storage selection."
                    )
                }

                let selection = try JSONDecoder().decode(
                    StorageSelection.self,
                    from: Data(contentsOf: selectionURL)
                )

                guard selection.path.hasPrefix("/") else {
                    throw storageFailure(
                        "Invalid saved storage location."
                    )
                }

                let selected = URL(
                    fileURLWithPath: selection.path,
                    isDirectory: true
                ).standardizedFileURL

                try validateStorageUITestPath(selected)

                guard !selection.useDefault ||
                        selected.path == defaultStorageURL.path else {

                    throw storageFailure(
                        "Inconsistent default storage selection."
                    )
                }

                homeDirURL = selected

                if selection.useDefault {
                    userDefaults.removeObject(
                        forKey: storagePreferenceKey
                    )
                } else {
                    userDefaults.set(
                        selected.path,
                        forKey: storagePreferenceKey
                    )
                }
            }

            try validateStorageUITestPath(
                homeDirURL.standardizedFileURL
            )

            try VMStorageRelocationPlan.recoverPendingActivation(
                recordURL: pendingURL,
                activeStorage: homeDirURL
            )

            // Do not silently create an empty library if
            // the previously selected external drive is offline.
            if fileManager.fileExists(
                atPath: selectionURL.path
            ) {

                let config = homeDirURL
                    .appendingPathComponent("Config")

                guard fileManager.fileExists(
                    atPath: config.path
                ) else {

                    throw storageFailure(
                        "The selected VM library is unavailable."
                    )
                }
            }

            return true

        } catch {

            let alert = NSAlert()

            alert.alertStyle = .critical
            alert.messageText = "VM storage recovery required"

            alert.informativeText =
                error.localizedDescription +
                "\n\nMacBox will close without opening the VM library."

            alert.addButton(withTitle: "OK")
            alert.runModal()

            return false
        }

        #endif
    }

    private func ensureStorageRelocationIsIdle() throws {

        guard currentRunningVM.isEmpty else {

            throw storageFailure(
                "Close all running virtual machines before relocating storage."
            )
        }

        // Also detect independently launched emulator processes.
        let process = Process()

        process.executableURL = URL(
            fileURLWithPath: "/usr/bin/pgrep"
        )

        process.arguments = ["-ix", "86Box"]

        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 1 else {

            throw storageFailure(
                "Close all 86Box instances before relocating storage."
            )
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier

        let otherMacBoxRunning =
            NSWorkspace.shared.runningApplications.contains {

                $0.processIdentifier != ownPID &&
                [
                    "Moonif.MacBox",
                    "io.github.settloe99.MacBox",
                    "io.github.settloe99.MacBoxReleaseTest"
                ].contains($0.bundleIdentifier ?? "")
            }

        guard !otherMacBoxRunning else {

            throw storageFailure(
                "Close other MacBox instances before relocating storage."
            )
        }
    }


    // Thread-safe communication between the filesystem
    // worker and the main application thread.
    private final class StorageWorkResult<Value>: @unchecked Sendable {

        private let lock = NSLock()
        private var result: Result<Value, Error>?

        func store(_ value: Result<Value, Error>) {

            lock.lock()
            defer { lock.unlock() }

            result = value
        }

        func read() -> Result<Value, Error>? {

            lock.lock()
            defer { lock.unlock() }

            return result
        }
    }

    private func performStorageWork<Value>(

        title: String = "Relocating VM storage",

        message: String,

        work: @escaping () throws -> Value

    ) throws -> Value {

        precondition(Thread.isMainThread)

        let outcome = StorageWorkResult<Value>()

        let panel = NSPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: 440,
                height: 140
            ),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false

        let heading = NSTextField(
            labelWithString: message
        )

        heading.alignment = .center
        heading.font = .systemFont(
            ofSize: 13,
            weight: .medium
        )

        heading.frame = NSRect(
            x: 20,
            y: 92,
            width: 400,
            height: 22
        )

        let progress = NSProgressIndicator(
            frame: NSRect(
                x: 30,
                y: 58,
                width: 380,
                height: 16
            )
        )

        progress.style = .bar
        progress.isIndeterminate = true

        let detail = NSTextField(
            labelWithString:
                "Large virtual disks may take some time."
        )

        detail.alignment = .center
        detail.textColor = .secondaryLabelColor

        detail.frame = NSRect(
            x: 20,
            y: 22,
            width: 400,
            height: 20
        )

        panel.contentView?.addSubview(heading)
        panel.contentView?.addSubview(progress)
        panel.contentView?.addSubview(detail)

        panel.center()

        // Filesystem work runs outside the main thread.
        DispatchQueue.global(qos: .userInitiated).async {

            outcome.store(
                Result {
                    try work()
                }
            )
        }

        // Poll completion from the modal run loop.
        // The worker never accesses AppKit controls.
        let timer = Timer(
            timeInterval: 0.1,
            repeats: true
        ) { _ in

            if outcome.read() != nil {
                NSApp.stopModal()
            }
        }

        RunLoop.main.add(
            timer,
            forMode: .modalPanel
        )

        progress.startAnimation(nil)
        panel.makeKeyAndOrderFront(nil)

        defer {

            timer.invalidate()
            progress.stopAnimation(nil)
            panel.orderOut(nil)
        }

        // Prevent returning before the worker has finished.
        repeat {
            _ = NSApp.runModal(for: panel)
        } while outcome.read() == nil

        guard let result = outcome.read() else {
            throw storageFailure(
                "Storage operation returned no result."
            )
        }

        return try result.get()
    }

    @discardableResult
    func relocateStorageSafely(
        to requestedDestination: URL,
        useDefault: Bool
    ) throws -> Bool {

        #if (DEBUG || MACBOX_RELEASE_TEST) && !MACBOX_STORAGE_UI_TEST

        throw storageFailure(
            "Storage relocation is disabled in this test configuration."
        )

        #else

        guard !storageRelocationInProgress else {
            throw storageFailure(
                "A storage relocation is already in progress."
            )
        }

        storageRelocationInProgress = true

        defer {
            storageRelocationInProgress = false
        }

        guard !storageRecoveryRequired else {

            throw storageFailure(
                "Restart MacBox to complete storage recovery."
            )
        }

        try ensureStorageRelocationIsIdle()

        let source = homeDirURL.standardizedFileURL

        let destination =
            requestedDestination.standardizedFileURL

        try validateStorageUITestPath(source)
        try validateStorageUITestPath(destination)

        if source.path == destination.path {
            return true
        }

        if useDefault {

            guard destination.path ==
                    defaultStorageURL.path else {

                throw storageFailure(
                    "Invalid default storage location."
                )
            }

            if !fileManager.fileExists(
                atPath: destination.path
            ) {

                try fileManager.createDirectory(
                    at: destination,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            }
        }

        let state = try storageStateDirectory()

        let selectionURL = state
            .appendingPathComponent("Selection.json")

        let pendingURL = state
            .appendingPathComponent("Pending.json")

        guard !fileManager.fileExists(
            atPath: pendingURL.path
        ) else {

            throw storageFailure(
                "A previous relocation requires recovery."
            )
        }

        let plan = try VMStorageRelocationPlan.make(
            source: source,
            destination: destination,
            vms: vmList
        )

        let alert = NSAlert()

        alert.alertStyle = .informational
        alert.messageText = "Change VM storage location?"

        alert.informativeText =
            "\(plan.items.count) registered VM folder(s) will be copied and verified.\n\n" +
            "Destination:\n\(destination.path)\n\n" +
            "Original VM files and unrelated files will be retained."

        alert.addButton(withTitle: "Relocate")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() ==
                .alertFirstButtonReturn else {
            return false
        }

        try ensureStorageRelocationIsIdle()

        let prepared = try performStorageWork(
            message: "Copying and verifying virtual machines..."
        ) {
            try plan.prepareRelocation()
        }

        try VMStorageRelocationPlan.beginActivation(
            prepared,
            recordURL: pendingURL
        )

        do {

            try ensureStorageRelocationIsIdle()

            try performStorageWork(
                message: "Verifying and publishing the new library..."
            ) {
                try VMStorageRelocationPlan.publish(prepared)
            }

            // Recheck emulator activity before activating
            // the replacement storage location.
            try ensureStorageRelocationIsIdle()

            // Commit the selected location before updating
            // the in-memory library and preference.
            let selection = StorageSelection(
                path: destination.path,
                useDefault: useDefault
            )

            guard (try? fileManager.destinationOfSymbolicLink(
                atPath: selectionURL.path
            )) == nil else {

                throw storageFailure(
                    "Unsafe storage selection record."
                )
            }

            try JSONEncoder().encode(selection).write(
                to: selectionURL,
                options: .atomic
            )

        } catch {

            let originalError = error

            do {

                try VMStorageRelocationPlan.recoverPendingActivation(
                    recordURL: pendingURL,
                    activeStorage: source
                )

            } catch {

                storageRecoveryRequired = true

                throw storageFailure(
                    "Relocation failed and recovery requires a restart.\n\n" +
                    error.localizedDescription
                )
            }

            throw originalError
        }

        // The storage selection is committed.
        // Never roll back to the old library from this point.
        homeDirURL = destination
        vmList = plan.updatedVMs

        if useDefault {

            userDefaults.removeObject(
                forKey: storagePreferenceKey
            )

        } else {

            userDefaults.set(
                destination.path,
                forKey: storagePreferenceKey
            )
        }

        vmsTableView.reloadData()

        // Refresh discovered VM-relative ROM paths.
        versionInfoObject.romsUrls.removeAll()
        checkForRoms()

        do {

            try VMStorageRelocationPlan.recoverPendingActivation(
                recordURL: pendingURL,
                activeStorage: destination
            )

        } catch {

            storageRecoveryRequired = true

            let warning = NSAlert()

            warning.alertStyle = .warning
            warning.messageText = "Storage relocated"

            warning.informativeText =
                "The new library is active, but transaction recovery requires a restart.\n\n" +
                error.localizedDescription

            warning.addButton(withTitle: "OK")
            warning.runModal()
        }

        return true

        #endif
    }

    // Check if 86Box is installed, and check for updated version
    func checkFor86Box(url: URL? = nil, appVer: String? = nil, buildVer: String? = nil, ignoreVersionCheck: Bool = false) {
        var localUrl: URL?

        if let url = url {
            // Updated 86Box app url
            localUrl = url
            versionInfoObject.emulatorAutoUrl = url

            if let appVer = appVer {
                emulatorAppVer = appVer
            }

            if let buildVer = buildVer {
                emulatorBuildVer = buildVer
            }
        }
        else {
            // Only discover globally registered 86Box in Release builds.
            // Development builds must not select the production emulator.
            #if !DEBUG && !MACBOX_RELEASE_TEST
            if let bundleURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.86Box.86Box") {
                versionInfoObject.emulatorAutoUrl = bundleURL
                localUrl = bundleURL
            }
            #endif

            // Check if there's a custom 86Box path set
            if versionInfoObject.emulatorCustomUrl != nil {
                localUrl = versionInfoObject.emulatorCustomUrl
            }

            if let localUrl = localUrl, !ignoreVersionCheck {
                // Get 86Box info.plist
                if let bundle = Bundle(url: localUrl) {
                    // Get the 86Box short version
                    if let shortVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String {
                        emulatorAppVer = shortVersion
                    }
                    // Get the 86Box bundle version
                    if let bundleVersion = bundle.infoDictionary?["CFBundleVersion"] as? String {
                        // 86Box build numbers can contain more than four digits.
                        // Read the complete final version component.
                        emulatorBuildVer = bundleVersion.components(separatedBy: ".").last ?? bundleVersion
                    }
                }
            }
        }

        fetchLatestOnlineBuildNumbers()
    }

    // Check all possible locations for 86Box ROMs
    func checkForRoms() {
        #if DEBUG || MACBOX_RELEASE_TEST
        NSLog("MacBoxDev: global ROM discovery disabled.")
        return
        #endif

        // Rebuild the discovery results rather than
        // accumulating previously discovered locations.
        versionInfoObject.romsUrls.removeAll()

        // Check location related to VMs
        for vm in vmList {
            if let vmPath = vm.path {
                let romsDirPath = vmPath + "/roms"
                var isDirectory : ObjCBool = false
                if fileManager.fileExists(atPath: romsDirPath, isDirectory: &isDirectory) {
                    if isDirectory.boolValue {
                        // ROMs directory exists; Check if it's not empty
                        if fileManager.sizeOfDirectory(atPath: romsDirPath) != 0 {
                            versionInfoObject.romsUrls.append(URL(fileURLWithPath: romsDirPath))
                        }
                    }
                }
            }
        }

        // Check location related to 86Box
        if let emulatorAutoPath = versionInfoObject.emulatorAutoUrl?.relativePath {
            let romsDirPath = emulatorAutoPath + "/roms"
            var isDirectory : ObjCBool = false
            if fileManager.fileExists(atPath: romsDirPath, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    // ROMs directory exists; Check if it's not empty
                    if fileManager.sizeOfDirectory(atPath: romsDirPath) != 0 {
                        versionInfoObject.romsUrls.append(URL(fileURLWithPath: romsDirPath))
                    }
                }
            }
        }

        if let emulatorCustomPath = versionInfoObject.emulatorCustomUrl?.relativePath {
            let romsDirPath = emulatorCustomPath + "/roms"
            var isDirectory : ObjCBool = false
            if fileManager.fileExists(atPath: romsDirPath, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    // ROMs directory exists; Check if it's not empty
                    if fileManager.sizeOfDirectory(atPath: romsDirPath) != 0 {
                        versionInfoObject.romsUrls.append(URL(fileURLWithPath: romsDirPath))
                    }
                }
            }
        }

        // Check location related to system library
        let appSupportDir = fileManager.urls(for: .applicationSupportDirectory, in: [.userDomainMask, .systemDomainMask])
        for dir in appSupportDir {
            for relativePath in [
                "86Box/roms",
                "net.86box.86Box/roms"
            ] {
                let romsURL = dir.appendingPathComponent(
                    relativePath,
                    isDirectory: true
                )

                guard romsURL.path ==
                        romsURL.resolvingSymlinksInPath().path
                else {
                    continue
                }

                var isDirectory: ObjCBool = false

                if fileManager.fileExists(
                    atPath: romsURL.path,
                    isDirectory: &isDirectory
                ),
                   isDirectory.boolValue,
                   fileManager.sizeOfDirectory(
                    atPath: romsURL.path
                   ) != 0,
                   !versionInfoObject.romsUrls.contains(romsURL) {

                    versionInfoObject.romsUrls.append(romsURL)
                }
            }
        }
    }

    // Fetch the latest 86Box build version, ROMs and MacBox version
    // MARK: - Shared update-check coordinator

    // Entry point for a user-initiated update check.
    @MainActor
    func checkForUpdatesManually() {

        fetchLatestOnlineBuildNumbers()
    }

    @MainActor
    func refreshUpdatesAfterInstallation() {

        fetchLatestOnlineBuildNumbers()
    }

    private func fetchLatestOnlineBuildNumbers() {

        Task { @MainActor in

            guard !self.isUpdateCheckRunning,
                  !self.isUpdateCheckQueued else {

                NSLog(
                    "MacBox: Duplicate update check suppressed."
                )

                return
            }

            self.isUpdateCheckQueued = true

            if self.hasActiveComponentInstallation {

                NSLog(
                    "MacBox: Update check deferred until installation completes."
                )
            }

            // Preserve the release metadata used by any
            // installation currently in progress.
            while self.hasActiveComponentInstallation {

                do {

                    try await Task.sleep(
                        nanoseconds: 250_000_000
                    )

                } catch {

                    self.isUpdateCheckQueued = false
                    return
                }
            }

            self.isUpdateCheckQueued = false
            self.isUpdateCheckRunning = true

            NSLog("MacBox: Shared update check started.")

            self.statusCheckMarkImage.isHidden = true
            self.statusXMarkImage.isHidden = true
            self.statusExclamationMarkImage.isHidden = true

            self.statusLabel.stringValue = NSLocalizedString(
                "Checking for updates...",
                comment: ""
            )

            self.spinningProgressIndicator.startAnimation(self)

            NotificationCenter.default.post(
                name: VersionInfoObject.updateCheckDidChange,
                object: self
            )

            defer {

                self.isUpdateCheckRunning = false

                self.updateVersionStatus()

                NotificationCenter.default.post(
                    name: VersionInfoObject.updateCheckDidChange,
                    object: self
                )
            }

            // Repeat the check if the selected channel changes
            // before the current check has completed.
            while true {

                let channel =
                    self.versionInfoObject.emulatorUpdateChannel

                await self.performUpdateCheck(
                    stableChannel: channel == "stable"
                )

                if channel ==
                    self.versionInfoObject.emulatorUpdateChannel {

                    break
                }
            }
        }
    }

    // Fetch and decode one update endpoint.
    private func fetchUpdatePayload<T: Decodable>(
        _ type: T.Type,
        from address: String
    ) async throws -> T {

        guard let url = URL(string: address),
              url.scheme == "https" else {

            throw NSError(
                domain: "MacBox.UpdateCheck",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Invalid update endpoint."
                ]
            )
        }

        var request = URLRequest(url: url)

        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData

        request.setValue(
            "MacBox",
            forHTTPHeaderField: "User-Agent"
        )

        if url.host == "api.github.com" {

            request.setValue(
                httpHeaderAcceptValue,
                forHTTPHeaderField: "Accept"
            )

            request.setValue(
                httpHeaderContentTypeValue,
                forHTTPHeaderField: "Content-Type"
            )
        }

        let data = try await UpdateCheckHTTP.data(
            for: request
        )

        do {

            return try JSONDecoder().decode(
                type,
                from: data
            )

        } catch {

            throw UpdateCheckFailure.invalidResponse(
                error.localizedDescription
            )
        }
    }

    // Resolve Assets availability using the installed
    // emulator and the selected update channel.
    @MainActor
    private func checkAssetsForUpdate(
        stableChannel: Bool
    ) async -> (
        availability: VersionInfoObject.UpdateAvailability,
        status: AssetsInstaller.UpdateStatus?
    ) {

        #if DEBUG && !MACBOX_RELEASE_TEST

        return (.notApplicable, nil)

        #else

        let candidate: URL

        #if MACBOX_RELEASE_TEST

        candidate = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(
                "MacBox-ReleaseTest/86Box.app",
                isDirectory: true
            )

        #else

        candidate = versionInfoObject.emulatorCustomUrl
            ?? versionInfoObject.emulatorAutoUrl
            ?? homeDirURL.appendingPathComponent(
                "86Box.app",
                isDirectory: true
            )

        #endif

        let emulatorURL: URL?

        if let bundle = Bundle(url: candidate),
           bundle.bundleIdentifier == "net.86Box.86Box" {

            emulatorURL = candidate.standardizedFileURL

        } else {

            emulatorURL = nil
        }

        let channel: AssetsRelease.Channel

        if stableChannel {

            // Stable Assets must match the installed emulator,
            // not the latest available online emulator release.
            guard let emulatorURL = emulatorURL else {

                return (.notApplicable, nil)
            }

            let infoPlistURL = emulatorURL.appendingPathComponent(
                "Contents/Info.plist"
            )

            guard let data = try? Data(contentsOf: infoPlistURL),
                  let info = (
                    try? PropertyListSerialization.propertyList(
                        from: data,
                        options: [],
                        format: nil
                    )
                  ) as? [String: Any],
                  let version =
                    info["CFBundleShortVersionString"] as? String,
                  !version.isEmpty else {

                return (
                    .unavailable(
                        .other(
                            "Unable to read the installed 86Box version."
                        )
                    ),
                    nil
                )
            }

            channel = .stable(version: version)

        } else {

            channel = .experimental
        }

        do {

            let status = try await AssetsInstaller.checkForUpdate(
                channel: channel,
                emulatorURL: emulatorURL
            )

            switch status {

            case .install, .update:

                return (.updateAvailable, status)

            case .current:

                return (.current, status)

            case .bundled, .externallyInstalled:

                return (.notApplicable, status)
            }

        } catch {

            let failure = UpdateCheckFailure.classify(error)

            NSLog(
                "MacBox: Assets update check failed: %@",
                failure.localizedDescription
            )

            return (
                .unavailable(failure),
                nil
            )
        }

        #endif
    }

    // Fetch all component information before publishing
    // a new shared update snapshot.
    @MainActor
    private func performUpdateCheck(
        stableChannel: Bool
    ) async {

        var results = VersionInfoObject.UpdateCheckResults()

        var emulatorRelease: GithubResponseObject?
        var romsRelease: GithubResponseObject?
        var macboxRelease: GithubResponseObject?

        var onlineEmulatorVersion = "0"

        // ------------------------------------
        // 86Box
        // ------------------------------------

        do {

            if stableChannel {

                let release = try await fetchUpdatePayload(
                    GithubResponseObject.self,
                    from: "https://api.github.com/repos/86Box/86Box/releases/latest"
                )

                guard let tag = release.tag_name,
                      tag.hasPrefix("v"),
                      tag.count > 1 else {

                    throw NSError(
                        domain: "MacBox.UpdateCheck",
                        code: 3,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Invalid stable emulator version."
                        ]
                    )
                }

                emulatorRelease = release
                onlineEmulatorVersion = String(tag.dropFirst())

            } else {

                let release = try await fetchUpdatePayload(
                    JenkinsResponseObject.self,
                    from: "https://ci.86box.net/job/86Box/lastStableBuild/api/json"
                )

                guard let build = release.number else {

                    throw NSError(
                        domain: "MacBox.UpdateCheck",
                        code: 4,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Invalid experimental emulator build."
                        ]
                    )
                }

                emulatorRelease =
                    release.toGithubResponseObject()

                onlineEmulatorVersion = String(build)
            }

        } catch {

            results.emulator = .unavailable(
                UpdateCheckFailure.classify(error)
            )

            NSLog(
                "MacBox: Emulator update check failed: %@",
                error.localizedDescription
            )
        }

        // ------------------------------------
        // 86Box ROMs
        // ------------------------------------

        do {

            let release = try await fetchUpdatePayload(
                GithubResponseObject.self,
                from: "https://api.github.com/repos/86Box/roms/commits/master"
            )

            guard let sha = release.sha,
                  !sha.isEmpty else {

                throw NSError(
                    domain: "MacBox.UpdateCheck",
                    code: 5,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Invalid ROM revision."
                    ]
                )
            }

            romsRelease = release

        } catch {

            results.roms = .unavailable(
                UpdateCheckFailure.classify(error)
            )

            NSLog(
                "MacBox: ROM update check failed: %@",
                error.localizedDescription
            )
        }

        // ------------------------------------
        // MacBox
        // ------------------------------------

        do {

            macboxRelease = try await fetchUpdatePayload(
                GithubResponseObject.self,
                from: "https://api.github.com/repos/settloe99/MacBox/releases/latest"
            )

        } catch {

            results.macbox = .unavailable(
                UpdateCheckFailure.classify(error)
            )

            NSLog(
                "MacBox: Application update check failed: %@",
                error.localizedDescription
            )
        }

        // ------------------------------------
        // 86Box Assets
        // ------------------------------------

        let assetsResult = await checkAssetsForUpdate(
            stableChannel: stableChannel
        )

        results.assets = assetsResult.availability

        // ------------------------------------
        // Calculate availability using the
        // currently installed component versions.
        // ------------------------------------

        if emulatorRelease != nil {

            let installedVersion = stableChannel
                ? emulatorAppVer
                : emulatorBuildVer

            results.emulator =
                onlineEmulatorVersion == installedVersion
                    ? .current
                    : .updateAvailable
        }

        // Refresh local ROM discovery before comparing
        // the installed and published revisions.
        #if !DEBUG && !MACBOX_RELEASE_TEST
        checkForRoms()
        #endif

        if let remoteSHA = romsRelease?.sha {

            let localSHA = userDefaults.string(
                forKey: "romsShaVersion"
            )

            let romsAreCurrent =
                versionInfoObject.hasInstalledRoms &&
                localSHA == String(remoteSHA)

            results.roms = romsAreCurrent
                ? .current
                : .updateAvailable
        }

        if let release = macboxRelease {

            let installedVersion = Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString"
            ) as? String

            let comparison =
                VersionInfoObject.macBoxReleaseComparison(
                    installed: installedVersion,
                    published: release.tag_name
                )

            if let comparison = comparison {

                results.macbox =
                    comparison == .orderedDescending
                        ? .updateAvailable
                        : .current

            } else {

                results.macbox = .unavailable(
                    .invalidResponse(
                        "Unable to compare the installed and published MacBox versions."
                    )
                )

                macboxRelease = nil
            }
        }

        // ------------------------------------
        // Publish the completed snapshot.
        // ------------------------------------

        versionInfoObject.emulatorUpdateObject =
            emulatorRelease

        versionInfoObject.romsUpdateObject =
            romsRelease

        versionInfoObject.macboxUpdateObject =
            macboxRelease

        versionInfoObject.assetsUpdateStatus =
            assetsResult.status

        versionInfoObject.updateResults = results

        emulatorOnlineVer = onlineEmulatorVersion

        NSLog(
            "MacBox: Update check completed. %d updates available.",
            numberOfUpdates
        )
    }

    // Update the main window using the shared results.
    @MainActor
    private func updateVersionStatus() {

        spinningProgressIndicator.stopAnimation(self)

        statusCheckMarkImage.isHidden = true
        statusXMarkImage.isHidden = true
        statusExclamationMarkImage.isHidden = true

        // Version Manager remains accessible even when
        // one or more online checks have failed.
        statusArrowImage.isHidden = false
        statusButton.isEnabled = true

        if versionInfoObject.emulatorAutoUrl == nil &&
            versionInfoObject.emulatorCustomUrl == nil {

            statusLabel.textColor = .systemRed

        } else {

            statusLabel.textColor = .secondaryLabelColor
        }

        // Preserve local-build presentation.
        if emulatorBuildVer == ".0.0" {

            statusLabel.stringValue = String(
                format: NSLocalizedString(
                    "86Box v%@ (Local Build)",
                    comment: ""
                ),
                emulatorAppVer
            )

            return
        }

        // Preserve missing-emulator presentation.
        guard emulatorBuildVer != "0" else {

            statusLabel.stringValue = NSLocalizedString(
                "86Box is not installed.",
                comment: ""
            )

            statusXMarkImage.isHidden = false

            return
        }

        let results = versionInfoObject.updateResults

        let updateString = numberOfUpdates == 1
            ? NSLocalizedString("update", comment: "")
            : NSLocalizedString("updates", comment: "")

        if numberOfUpdates > 0 {

            statusLabel.stringValue = String(
                format: NSLocalizedString(
                    "86Box v%@ (Build %@). Version status: %d %@ available.",
                    comment: ""
                ),
                emulatorAppVer,
                emulatorBuildVer,
                numberOfUpdates,
                updateString
            )

            if results.hasUnavailableChecks {

                statusLabel.stringValue += NSLocalizedString(
                    " Some checks failed.",
                    comment: ""
                )
            }

            statusExclamationMarkImage.isHidden = false

        } else if results.hasUnavailableChecks {

            statusLabel.stringValue = String(
                format: NSLocalizedString(
                    "86Box v%@ (Build %@). Version status: unable to check.",
                    comment: ""
                ),
                emulatorAppVer,
                emulatorBuildVer
            )

        } else {

            statusLabel.stringValue = String(
                format: NSLocalizedString(
                    "86Box v%@ (Build %@). Version status: up-to-date.",
                    comment: ""
                ),
                emulatorAppVer,
                emulatorBuildVer
            )

            statusCheckMarkImage.isHidden = false
        }
    }

    // Add VM to the table view
    func addVM(vm: VM, vmTemplate: VMTemplate? = nil) {
        #if DEBUG

        NSLog("MacBoxDev: VM creation remains disabled.")
        return

        #elseif MACBOX_STORAGE_UI_TEST && MACBOX_RELEASE_TEST

        let activeStorage = homeDirURL.standardizedFileURL

        do {
            try validateStorageUITestPath(activeStorage)
        } catch {
            NSLog("MacBoxStorageTest: Unsafe storage location.")
            return
        }

        // Only permit loading our two existing dummy VMs.
        // Creation and import remain disabled.
        guard vmTemplate == nil,
              let name = vm.name,
              ["Storage Test 98", "Storage Test XP"].contains(name),
              let path = vm.path else {

            NSLog("MacBoxStorageTest: Unrecognised test VM.")
            return
        }

        let proposedDestination = URL(
            fileURLWithPath: path,
            isDirectory: true
        ).standardizedFileURL

        let allowedFolderPattern =
            #"\A"# +
            NSRegularExpression.escapedPattern(for: name) +
            #"(?: \(Relocated [1-9][0-9]*\))*\z"#

        let validFolderName =
            proposedDestination.lastPathComponent.range(
                of: allowedFolderPattern,
                options: .regularExpression
            ) != nil

        let configuration = proposedDestination
            .appendingPathComponent("86box.cfg")

        guard validFolderName,
              proposedDestination.deletingLastPathComponent().path ==
                activeStorage.path,
              proposedDestination.path ==
                proposedDestination.resolvingSymlinksInPath().path,
              let directoryAttributes = try? fileManager.attributesOfItem(
                atPath: proposedDestination.path
              ),
              directoryAttributes[.type] as? FileAttributeType ==
                .typeDirectory,
              configuration.path ==
                configuration.resolvingSymlinksInPath().path,
              let configAttributes = try? fileManager.attributesOfItem(
                atPath: configuration.path
              ),
              configAttributes[.type] as? FileAttributeType ==
                .typeRegular else {

            NSLog("MacBoxStorageTest: Unsafe test VM path.")
            return
        }

        #elseif MACBOX_RELEASE_TEST

        let proposedDestination: URL

        do {

            guard validateReleaseTestVMRoot() else {

                throw vmManagementFailure(
                    "Release-Test storage is outside the isolated laboratory."
                )
            }

            if let existingPath = vm.path {

                guard existingPath.hasPrefix("/") else {

                    throw vmManagementFailure(
                        "The registered test VM path is invalid."
                    )
                }

                let existingURL = URL(
                    fileURLWithPath: existingPath,
                    isDirectory: true
                ).standardizedFileURL

                guard isSafeReleaseTestVMDirectory(existingURL) else {

                    throw vmManagementFailure(
                        "The registered VM is outside the permitted test laboratory or contains unsafe files."
                    )
                }

                proposedDestination = existingURL

            } else {

                guard let name = vm.name,

                    !name.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty else {

                    throw vmManagementFailure(
                        "A test virtual machine name is required."
                    )
                }

                proposedDestination =
                    try createReleaseTestVMDirectory()
            }

        } catch {

            NSLog(
                "MacBoxReleaseTest: VM registration blocked: %@",
                error.localizedDescription
            )

            if vm.path == nil {

                showVMManagementError(error)
            }

            return
        }

        #endif

        // Make sure vm has a path
        var fixedVM = vm

        #if MACBOX_RELEASE_TEST && !MACBOX_STORAGE_UI_TEST && !DEBUG

        fixedVM.path = proposedDestination.path

        #endif

        if fixedVM.path == nil {
            var defaultPath = homeDirURL
            if #available(macOS 13.0, *) {
                defaultPath = homeDirURL.appending(component: "\(vm.name?.replacingOccurrences(of: "/", with: "") ?? "")")
            } else {
                // Fallback on earlier versions
                defaultPath = homeDirURL.appendingPathComponent("\(vm.name?.replacingOccurrences(of: "/", with: "")  ?? "")")
            }

            // Check if path was used before
            if fileManager.fileExists(atPath: defaultPath.path) {
                defaultPath = homeDirURL.appendingPathComponent(UUID().uuidString)
            }

            fixedVM.path = defaultPath.path
        }

        // Create all VM paths
        setAllVMPaths(vmPath: fixedVM.path ?? "")

        // Copy template config file
        if vmTemplate != nil, let templateConfigPath = vmTemplate?.configPath {
            let ini = IniParser()

            // Copy config file
            let vmConfigPath = fixedVM.path?.appending("/86box.cfg") ?? ""
            do{
                try fileManager.copyItem(atPath: templateConfigPath, toPath: vmConfigPath)
            } catch {
                print("Error: \(error.localizedDescription)")
            }

            // Copy shader file
            if vmTemplate?.useShader == true {
                // Get VM template shader path
                if let templateInfoPath = vmTemplate?.infoPath {
                    if let vmShaderFileName = ini.parseConfig(templateInfoPath)["Shader"]?["video_gl_shader"] {
                        // Get the shader file from the main bundle
                        if let vmTemplateBundleShaderPath = Bundle.main.path(forResource: vmShaderFileName, ofType: nil, inDirectory: "Shaders") {
                            // Copy shader file to VM shaders directory
                            let vmShaderPath = fixedVM.path?.appending("/shaders/\(vmShaderFileName)") ?? ""
                            do{
                                try fileManager.copyItem(atPath: vmTemplateBundleShaderPath, toPath: vmShaderPath)
                            } catch {
                                print("Error: \(error.localizedDescription)")
                            }
                            // Get shader config
                            let vmShaderRenderer = ini.parseConfig(templateInfoPath)["Shader"]?["vid_renderer"] ?? ""
                            let vmShaderOverscan = ini.parseConfig(templateInfoPath)["Shader"]?["enable_overscan"] ?? "0"
                            let vmShaderCGAContrast = ini.parseConfig(templateInfoPath)["Shader"]?["vid_cga_contrast"] ?? "0"
                            // Write shader config
                            var vmConfigURL: URL?
                            if #available(macOS 13.0, *) {
                                vmConfigURL = URL(filePath: vmConfigPath)
                            } else {
                                // Fallback on earlier versions
                                vmConfigURL = URL(fileURLWithPath: vmConfigPath)
                            }
                            if let url = vmConfigURL {
                                // Read and create VM config file
                                var shaderConfigString = ""
                                do {
                                    try shaderConfigString = String(contentsOfFile: url.path, encoding: .utf8)
                                    shaderConfigString.append("\n[General]\nvid_renderer = \(vmShaderRenderer)\nvideo_gl_shader = \(vmShaderPath)\nenable_overscan = \(vmShaderOverscan)\nvid_cga_contrast = \(vmShaderCGAContrast)\n")
                                } catch {
                                    print("Error: \(error.localizedDescription)")
                                }

                                // Write VM config file
                                if shaderConfigString != "" {
                                    do {
                                        try shaderConfigString.write(to: url, atomically: true, encoding: .utf8)
                                    } catch {
                                        print("Error: \(error.localizedDescription)")
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Create disk if available
            let hddParams = ini.parseConfig(templateConfigPath)["Hard disks"]?["hdd_01_parameters"] ?? ""
            let hddParamsSplit = hddParams.split(separator: ",")
            var hddS: Int64 = 0
            var hddH: Int64 = 0
            var hddC: Int64 = 0
            if hddParamsSplit.count > 0 {
                hddS = Int64(hddParamsSplit[0].trimmingCharacters(in: .whitespaces)) ?? 0
                hddH = Int64(hddParamsSplit[1].trimmingCharacters(in: .whitespaces)) ?? 0
                hddC = Int64(hddParamsSplit[2].trimmingCharacters(in: .whitespaces)) ?? 0
            }
            // Calculate hdd size
            let vmTemplateHDDSize = hddS * hddH * hddC * 512
            if vmTemplateHDDSize > 0 {
                let rawData = Data(count: Int(vmTemplateHDDSize))
                fileManager.createFile(atPath: fixedVM.path?.appending("/disks/hdd.IMG") ?? "", contents: rawData, attributes: nil)
            }
        }

        vmList.append(fixedVM)
        vmsTableView.reloadData()
        writeConfigFile()

        // Select last added VM
        let lastIndex = vmList.count - 1
        let indexSet = IndexSet(integer: lastIndex)
        vmsTableView.selectRowIndexes(indexSet, byExtendingSelection: false)
        vmsTableView.scrollRowToVisible(lastIndex)
        selectTableRow(row: lastIndex)
    }

    // Delete selected VM
    func deleteVM() {
        if currentSelectedVM != nil {
            // Show confirmation alert
            let alert = NSAlert()

            alert.messageText = NSLocalizedString("Do you want to remove the selected VM?", comment: "")
            alert.informativeText = NSLocalizedString("This will only remove it from MacBox. If you also want to remove the VM files, check the option below.", comment: "")
            alert.alertStyle = .critical
            alert.addButton(withTitle: NSLocalizedString("Remove", comment: "")).bezelColor = .controlAccentColor
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))

            // Add delete option accessory view
            let deleteOptionButton = NSButton(checkboxWithTitle: NSLocalizedString("Send the selected VM and all its files to trash", comment: ""), target: nil, action: nil)
            alert.accessoryView = deleteOptionButton

            // Show the alert
            let alertResult = alert.runModal()

            // User pressed the Remove button
            if alertResult == .alertFirstButtonReturn {
                // Send vm files to trash
                if deleteOptionButton.state == .on {
                    if let vmPath = vmList[currentSelectedVM ?? 0].path {
                        // Check the VM config file for HDDs that are located outside the VM path
                        if let vmConfigPath = currentVMConfigPath {
                            let ini = IniParser()
                            // Iterate through the list of HDDs and send them to trash
                            if let hddPaths = ini.parseConfig(vmConfigPath)["Hard disks"] {
                                for hddPath in hddPaths {
                                    if hddPath.key.hasSuffix("_fn") {
                                        do {
                                            try fileManager.trashItem(at: URL(fileURLWithPath:hddPath.value), resultingItemURL: nil)
                                        } catch {
                                            print("Error: \(error.localizedDescription)")
                                        }
                                    }
                                }
                            }
                        }
                        do {
                            try fileManager.trashItem(at: URL(fileURLWithPath:vmPath), resultingItemURL: nil)
                        } catch {
                            print("Error: \(error.localizedDescription)")
                        }
                    }
                }

                // Remove vm from list
                vmList.remove(at: currentSelectedVM!)
                vmsTableView.reloadData()
                writeConfigFile()
            }
        }
    }

    // MARK: - Custom template management

    private func ensureCustomTemplateManagementIsAllowed() throws {

        #if DEBUG || MACBOX_STORAGE_UI_TEST

        throw vmManagementFailure(
            "Custom template management is unavailable in this test configuration."
        )

        #else

        guard !storageRelocationInProgress,
            !storageRecoveryRequired,
            !vmFolderRecoveryRequired,
            !hasActiveComponentInstallation else {

            throw vmManagementFailure(
                "Complete the current storage or component operation first."
            )
        }

        try ensureStorageRelocationIsIdle()

        let renameRecord =
            try vmFolderRenameRecordURL()

        let duplicationRecord =
            try vmDuplicationRecordURL()

        let renamePending =
            try VMStorageRelocationPlan
                .hasPendingVMFolderRename(
                    recordURL: renameRecord
                )

        let duplicationPending =
            try VMStorageRelocationPlan
                .hasPendingVMDuplication(
                    recordURL: duplicationRecord
                )

        guard !renamePending,
            !duplicationPending else {

            throw vmManagementFailure(
                "A pending VM management transaction requires recovery. Restart MacBox before continuing."
            )
        }

        #endif
    }

    @objc private func tableViewSaveAsTemplateAction(
        _ sender: AnyObject
    ) {

        let row = vmsTableView.clickedRow

        guard vmList.indices.contains(row) else {
            return
        }

        do {

            if let window = view.window {

                guard window.makeFirstResponder(nil) else {
                    return
                }
            }

            let target = try vmRenameTarget(
                row: row
            )

            try ensureCustomTemplateManagementIsAllowed()

            try ensureVMDuplicationIsAllowed(
                target: target
            )

            let original = vmList[row]

            let alert = NSAlert()

            alert.alertStyle = .informational

            alert.messageText = NSLocalizedString(
                "Save as Template",
                comment: ""
            )

            alert.informativeText = """

            Save the hardware configuration of \(target.name ?? "this virtual machine") as a reusable template.

            Virtual disks, attached media, saved machine state and inherited machine identities will not be included.
            """

            let accessory = NSView(
                frame: NSRect(
                    x: 0,
                    y: 0,
                    width: 360,
                    height: 170
                )
            )

            let nameLabel = NSTextField(
                labelWithString: NSLocalizedString(
                    "Template name",
                    comment: ""
                )
            )

            nameLabel.font =
                .systemFont(ofSize: 12, weight: .medium)

            nameLabel.frame = NSRect(
                x: 0,
                y: 150,
                width: 360,
                height: 18
            )

            let nameField = NSTextField(
                frame: NSRect(
                    x: 0,
                    y: 120,
                    width: 360,
                    height: 24
                )
            )

            nameField.stringValue = String(
                (target.name ?? "Custom Template")
                    .prefix(32)
            )

            let descriptionLabel = NSTextField(
                labelWithString: NSLocalizedString(
                    "Description",
                    comment: ""
                )
            )

            descriptionLabel.font =
                .systemFont(ofSize: 12, weight: .medium)

            descriptionLabel.frame = NSRect(
                x: 0,
                y: 94,
                width: 360,
                height: 18
            )

            let descriptionScroll = NSScrollView(
                frame: NSRect(
                    x: 0,
                    y: 0,
                    width: 360,
                    height: 88
                )
            )

            descriptionScroll.borderType = .bezelBorder
            descriptionScroll.hasVerticalScroller = true
            descriptionScroll.hasHorizontalScroller = false

            let descriptionView = NSTextView(
                frame: NSRect(
                    origin: .zero,
                    size: descriptionScroll.contentSize
                )
            )

            descriptionView.isRichText = false
            descriptionView.importsGraphics = false

            descriptionView.font =
                .systemFont(ofSize: 13)

            descriptionView.string =
                original.description ?? ""

            descriptionView.isVerticallyResizable = true
            descriptionView.isHorizontallyResizable = false

            descriptionView.autoresizingMask = [.width]

            descriptionView.textContainer?.widthTracksTextView =
                true

            descriptionScroll.documentView =
                descriptionView

            accessory.addSubview(nameLabel)
            accessory.addSubview(nameField)
            accessory.addSubview(descriptionLabel)
            accessory.addSubview(descriptionScroll)

            alert.accessoryView = accessory

            alert.addButton(
                withTitle: NSLocalizedString(
                    "Save Template",
                    comment: ""
                )
            )

            alert.addButton(
                withTitle: NSLocalizedString(
                    "Cancel",
                    comment: ""
                )
            )

            alert.window.initialFirstResponder =
                nameField

            guard alert.runModal() ==
                    .alertFirstButtonReturn else {

                return
            }

            let name = nameField.stringValue
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )

            let description =
                descriptionView.string

            guard !name.isEmpty,
                name.count <= 32,
                !name.unicodeScalars.contains(where: {

                    CharacterSet.controlCharacters
                        .contains($0)

                }) else {

                throw vmManagementFailure(
                    "Enter a valid template name of up to 32 characters."
                )
            }

            guard description.count <= 2048 else {

                throw vmManagementFailure(
                    "Template descriptions must not exceed 2048 characters."
                )
            }

            // Revalidate after the modal dialogue,
            // before starting filesystem work.

            try ensureCustomTemplateManagementIsAllowed()

            try ensureVMDuplicationIsAllowed(
                target: target
            )

            let source = URL(
                fileURLWithPath: target.path,
                isDirectory: true
            ).standardizedFileURL

            let root = try VMStorageRelocationPlan
                .customVMTemplateRoot()

            let machineLogo =
                vmList[target.row].logo

            storageRelocationInProgress = true

            defer {
                storageRelocationInProgress = false
            }

            let template = try performStorageWork(
                title: "Saving Custom Template",
                message:
                    "Preparing configuration and verifying template resources…"
            ) {

                try VMStorageRelocationPlan
                    .saveCustomVMTemplate(
                        source: source,
                        root: root,
                        name: name,
                        description: description,
                        machineLogo: machineLogo
                    )
            }

            let confirmation = NSAlert()

            confirmation.alertStyle = .informational

            confirmation.messageText =
                "Custom template saved"

            confirmation.informativeText = """

            \(template.name) is now available in the Add Virtual Machine template selector.
            """

            confirmation.addButton(withTitle: "OK")

            confirmation.runModal()

        } catch {

            showVMManagementError(error)
        }
    }

    @objc private func manageCustomTemplatesAction(
        _ sender: AnyObject
    ) {

        do {

            try ensureCustomTemplateManagementIsAllowed()

            let root = try VMStorageRelocationPlan
                .customVMTemplateRoot()

            let templates = try VMStorageRelocationPlan
                .listCustomVMTemplates(
                    root: root
                )

            guard !templates.isEmpty else {

                let alert = NSAlert()

                alert.alertStyle = .informational

                alert.messageText =
                    "No custom templates"

                alert.informativeText =
                    "To create a reusable template, right-click a virtual machine and select Save as Template."

                alert.addButton(withTitle: "OK")

                alert.runModal()

                return
            }

            let alert = NSAlert()

            alert.alertStyle = .informational

            alert.messageText = NSLocalizedString(
                "Manage Custom Templates",
                comment: ""
            )

            alert.informativeText = """

            Select a custom template to remove.

            Removing a template will not affect any virtual machines created from it or any built-in templates.
            """

            let selector = NSPopUpButton(
                frame: NSRect(
                    x: 0,
                    y: 0,
                    width: 360,
                    height: 26
                ),
                pullsDown: false
            )

            selector.addItems(
                withTitles: templates.map { $0.name }
            )

            selector.selectItem(at: 0)

            alert.accessoryView = selector

            alert.addButton(
                withTitle: NSLocalizedString(
                    "Remove…",
                    comment: ""
                )
            )

            alert.addButton(
                withTitle: NSLocalizedString(
                    "Cancel",
                    comment: ""
                )
            )

            guard alert.runModal() ==
                    .alertFirstButtonReturn else {

                return
            }

            let selectedIndex =
                selector.indexOfSelectedItem

            guard templates.indices.contains(
                selectedIndex
            ) else {

                return
            }

            let selected =
                templates[selectedIndex]

            let confirmation = NSAlert()

            confirmation.alertStyle = .warning

            confirmation.messageText =
                "Remove custom template?"

            confirmation.informativeText = """

            "\(selected.name)" will be moved to the Trash.

            Existing virtual machines will remain unchanged.
            """

            // Make cancellation the default for
            // the destructive confirmation dialogue.

            confirmation.addButton(
                withTitle: NSLocalizedString(
                    "Cancel",
                    comment: ""
                )
            )

            confirmation.addButton(
                withTitle: NSLocalizedString(
                    "Move to Trash",
                    comment: ""
                )
            )

            guard confirmation.runModal() ==
                    .alertSecondButtonReturn else {

                return
            }

            try ensureCustomTemplateManagementIsAllowed()

            try VMStorageRelocationPlan
                .deleteCustomVMTemplate(
                    root: root,
                    id: selected.id
                )

        } catch {

            showVMManagementError(error)
        }
    }

    // MARK: - Custom template VM creation

    var vmManagementNeedsRecovery: Bool {

        vmFolderRecoveryRequired
    }

    func createVMFromCustomTemplate(
        vm: VM,
        templateID: UUID
    ) throws {

        #if DEBUG || MACBOX_STORAGE_UI_TEST

        throw vmManagementFailure(
            "Custom template creation is unavailable in this test configuration."
        )

        #else

        guard !storageRelocationInProgress,

            !storageRecoveryRequired,

            !vmFolderRecoveryRequired,

            !hasActiveComponentInstallation else {

            throw vmManagementFailure(
                "Complete the current storage or component operation first."
            )
        }

        try ensureStorageRelocationIsIdle()

        let library = homeDirURL.standardizedFileURL

        let parent: URL

        #if MACBOX_RELEASE_TEST

        guard validateReleaseTestVMRoot() else {

            throw vmManagementFailure(
                "The Release-Test library could not be validated."
            )
        }

        parent = releaseTestVMManagementLab

        guard parent.path ==
                parent.resolvingSymlinksInPath().path else {

            throw vmManagementFailure(
                "The Release-Test laboratory is unsafe."
            )
        }

        if !fileManager.fileExists(atPath: parent.path) {

            try fileManager.createDirectory(

                at: parent,

                withIntermediateDirectories: false,

                attributes: [
                    .posixPermissions: 0o700
                ]
            )
        }

        guard isSafeReleaseTestDirectory(parent) else {

            throw vmManagementFailure(
                "The Release-Test laboratory could not be validated."
            )
        }

        #else

        parent = library

        #endif

        let templateRoot =
            try VMStorageRelocationPlan
                .customVMTemplateRoot()

        let recordURL =
            try vmDuplicationRecordURL()

        let renameRecordURL =
            try vmFolderRenameRecordURL()

        let renamePending =
            try VMStorageRelocationPlan
                .hasPendingVMFolderRename(
                    recordURL: renameRecordURL
                )

        let duplicationPending =
            try VMStorageRelocationPlan
                .hasPendingVMDuplication(
                    recordURL: recordURL
                )

        guard !renamePending,

            !duplicationPending else {

            vmFolderRecoveryRequired = true

            storageRecoveryRequired = true

            throw vmManagementFailure(
                "An existing VM management transaction requires recovery."
            )
        }

        let destination = parent.appendingPathComponent(

            "VM-" + UUID().uuidString,

            isDirectory: true
        )

        let originalVMs = vmList

        let managementLab =
            usesVMFolderManagementLab

        let creation =
            VMStorageRelocationPlan.CustomTemplateCreation(

                root: templateRoot,

                id: templateID,

                vm: vm
            )

        storageRelocationInProgress = true

        defer {

            storageRelocationInProgress = false
        }

        do {

            let candidate = try performStorageWork(

                title: "Creating Virtual Machine",

                message:
                    "Preparing virtual machine from custom template…"

            ) {

                try VMStorageRelocationPlan
                    .duplicateVMDirectory(

                        library: library,

                        vms: originalVMs,

                        row: nil,

                        newName: vm.name ?? "",

                        destination: destination,

                        recordURL: recordURL,

                        managementLab: managementLab,

                        mode: .configurationOnly,

                        templateCreation: creation
                    )
            }

            vmList = candidate

        } catch {

            let operationError = error

            var committed = false

            do {

                if try VMStorageRelocationPlan
                    .hasPendingVMDuplication(
                        recordURL: recordURL
                    ) {

                    try ensureStorageRelocationIsIdle()

                    try VMStorageRelocationPlan
                        .recoverVMDuplication(

                            library: library,

                            recordURL: recordURL,

                            managementLab: managementLab
                        )

                    let registry = library
                        .appendingPathComponent("Config")

                    let recovered = try JSONDecoder().decode(

                        [VM].self,

                        from: Data(contentsOf: registry)
                    )

                    vmList = recovered

                    committed = recovered.contains(where: {

                        $0.path == destination.path
                    })
                }

            } catch {

                vmFolderRecoveryRequired = true

                storageRecoveryRequired = true

                throw vmManagementFailure(

                    "Automatic template VM creation recovery failed: " +

                    error.localizedDescription +

                    "\n\nMacBox must close to protect the VM library."
                )
            }

            guard committed else {

                throw operationError
            }
        }

        vmsTableView.reloadData()

        if !vmList.isEmpty {

            reselectTableRow(
                row: vmList.count - 1
            )
        }

        NSLog(

            "MacBox: Created virtual machine from custom template at %@.",

            destination.path
        )

        #endif
    }

    // MARK: - Virtual machine duplication

    private func ensureVMDuplicationIsAllowed(
        target: VMRenameTarget
    ) throws {

        #if DEBUG || MACBOX_STORAGE_UI_TEST

        throw vmManagementFailure(
            "VM duplication is unavailable in this test configuration."
        )

        #else

        guard !storageRelocationInProgress,

            !storageRecoveryRequired,

            !vmFolderRecoveryRequired else {

            throw vmManagementFailure(
                "Complete the current storage operation before duplicating a virtual machine."
            )
        }

        guard !hasActiveComponentInstallation else {

            throw vmManagementFailure(
                "Complete the current component installation before duplicating a virtual machine."
            )
        }

        try ensureStorageRelocationIsIdle()

        let current = try vmRenameTarget(
            row: target.row
        )

        guard current.path == target.path,

            current.name == target.name,

            target.path.hasPrefix("/") else {

            throw vmManagementFailure(
                "The virtual machine changed while the duplication dialogue was open."
            )
        }

        let source = URL(

            fileURLWithPath: target.path,

            isDirectory: true

        ).standardizedFileURL

        #if MACBOX_RELEASE_TEST

        guard isSafeReleaseTestVMDirectory(source),

            source.deletingLastPathComponent()
                .standardizedFileURL.path ==
                releaseTestVMManagementLab.path else {

            throw vmManagementFailure(
                "Only disposable VMs inside VM-Management-Lab can be duplicated in Release-Test."
            )
        }

        #else

        guard source.deletingLastPathComponent()
                .standardizedFileURL.path ==
                homeDirURL.standardizedFileURL.path else {

            throw vmManagementFailure(
                "Only VM folders directly inside the configured MacBox storage directory can be duplicated."
            )
        }

        #endif

        #endif
    }

    private func duplicateRegisteredVM(
        target: VMRenameTarget,
        newName: String,
        mode: VMStorageRelocationPlan.DuplicationMode = .full
    ) throws {

        try ensureVMDuplicationIsAllowed(
            target: target
        )

        let source = URL(

            fileURLWithPath: target.path,

            isDirectory: true

        ).standardizedFileURL

        // Display names must not determine filesystem
        // destinations. Allocate an independent folder.

        let destination = source
            .deletingLastPathComponent()
            .appendingPathComponent(

                "VM-" + UUID().uuidString,

                isDirectory: true
            )

        let recordURL =
            try vmDuplicationRecordURL()

        let renameRecordURL =
            try vmFolderRenameRecordURL()

        let renamePending =
            try VMStorageRelocationPlan
                .hasPendingVMFolderRename(

                    recordURL: renameRecordURL
                )

        let duplicationPending =
            try VMStorageRelocationPlan
                .hasPendingVMDuplication(

                    recordURL: recordURL
                )

        guard !renamePending,

            !duplicationPending else {

            vmFolderRecoveryRequired = true

            storageRecoveryRequired = true

            throw vmManagementFailure(
                "An existing VM management transaction requires recovery. MacBox must close before continuing."
            )
        }

        // Capture immutable data before starting the
        // background worker. It must not access AppKit
        // controls or live controller properties.

        let library = homeDirURL

        let originalVMs = vmList

        let row = target.row

        let managementLab =
            usesVMFolderManagementLab

        storageRelocationInProgress = true

        defer {

            storageRelocationInProgress = false
        }

        do {

            let progressTitle: String
            let progressMessage: String

            switch mode {

            case .full:

                progressTitle =
                    "Duplicating Virtual Machine"

                progressMessage =
                    "Copying and verifying virtual machine files…"

            case .configurationOnly:

                progressTitle =
                    "Duplicating VM Configuration"

                progressMessage =
                    "Preparing configuration and required resources…"
            }

            let candidate = try performStorageWork(

                title: progressTitle,

                message: progressMessage

            ) {

                try VMStorageRelocationPlan
                    .duplicateVMDirectory(

                        library: library,

                        vms: originalVMs,

                        row: row,

                        newName: newName,

                        destination: destination,

                        recordURL: recordURL,

                        managementLab: managementLab,

                        mode: mode
                    )
            }

            // The background transaction has already
            // persisted the complete updated registry.

            vmList = candidate

        } catch {

            let operationError = error

            do {

                if try VMStorageRelocationPlan
                    .hasPendingVMDuplication(

                        recordURL: recordURL
                    ) {

                    try ensureStorageRelocationIsIdle()

                    try VMStorageRelocationPlan
                        .recoverVMDuplication(

                            library: library,

                            recordURL: recordURL,

                            managementLab: managementLab
                        )

                    let registryURL = library
                        .appendingPathComponent(
                            "Config"
                        )

                    let recoveredVMs =
                        try JSONDecoder().decode(

                            [VM].self,

                            from: Data(
                                contentsOf: registryURL
                            )
                        )

                    vmList = recoveredVMs

                    // The duplicate may already have
                    // committed before a cleanup error.

                    if recoveredVMs.contains(where: {

                        $0.path == destination.path &&
                        $0.name == newName

                    }) {

                        NSLog(
                            "MacBox: VM duplication completed through recovery."
                        )

                        return
                    }
                }

            } catch {

                vmFolderRecoveryRequired = true

                storageRecoveryRequired = true

                throw vmManagementFailure(

                    "Automatic VM duplication recovery failed: " +

                    error.localizedDescription +

                    "\n\nMacBox must close to protect the VM library."
                )
            }

            throw operationError
        }

        NSLog(

            "MacBox: Virtual machine duplicated as %@ at %@.",

            newName,

            destination.path
        )
    }

    // Copy the selected VM using a user-defined name.

    private func copyVM(row: Int) {

        guard vmList.indices.contains(row) else {

            return
        }

        do {

            // Finish any active details-panel editing
            // before capturing the selected VM.

            if let window = view.window {

                guard window.makeFirstResponder(nil) else {

                    return
                }
            }

            let target = try vmRenameTarget(
                row: row
            )

            try ensureVMDuplicationIsAllowed(
                target: target
            )

            let alert = NSAlert()

            alert.alertStyle = .informational

            alert.messageText = NSLocalizedString(

                "Duplicate Virtual Machine",

                comment: ""
            )

            alert.informativeText = """

            Create a new virtual machine based on \(target.name ?? "this virtual machine").

            Choose whether to copy the entire virtual machine or only its hardware configuration. The original virtual machine will remain unchanged.
            """

            let nameField = NSTextField(

                frame: NSRect(

                    x: 0,

                    y: 0,

                    width: 360,

                    height: 24
                )
            )

            let suffix = " (Copy)"

            let originalName =
                target.name ?? "Virtual Machine"

            // Keep the suggested name within the
            // existing 32-character display-name limit.

            nameField.stringValue =

                String(
                    originalName.prefix(
                        nameTextFieldMaxLimit - suffix.count
                    )
                ) + suffix

            nameField.placeholderString =
                NSLocalizedString(

                    "New virtual machine name",

                    comment: ""
                )

            // Construct the duplication dialogue accessory
            // without requiring storyboard changes.

            let accessory = NSView(

                frame: NSRect(

                    x: 0,

                    y: 0,

                    width: 360,

                    height: 166
                )
            )

            let nameLabel = NSTextField(

                labelWithString: NSLocalizedString(

                    "New virtual machine name",

                    comment: ""
                )
            )

            nameLabel.frame = NSRect(

                x: 0,

                y: 146,

                width: 360,

                height: 18
            )

            nameLabel.font =
                .systemFont(ofSize: 12, weight: .medium)

            nameField.frame = NSRect(

                x: 0,

                y: 116,

                width: 360,

                height: 24
            )

            let modeLabel = NSTextField(

                labelWithString: NSLocalizedString(

                    "Duplication mode",

                    comment: ""
                )
            )

            modeLabel.frame = NSRect(

                x: 0,

                y: 90,

                width: 360,

                height: 18
            )

            modeLabel.font =
                .systemFont(ofSize: 12, weight: .medium)

            let modeControl = NSSegmentedControl(

                labels: [

                    NSLocalizedString(

                        "Full duplicate",

                        comment: ""
                    ),

                    NSLocalizedString(

                        "Configuration only",

                        comment: ""
                    )
                ],

                trackingMode: .selectOne,

                target: nil,

                action: nil
            )

            modeControl.frame = NSRect(

                x: 0,

                y: 60,

                width: 360,

                height: 24
            )

            // Preserve the existing duplication behaviour
            // unless the user selects Configuration only.

            modeControl.selectedSegment = 0

            let modeDescription = NSTextField(

                wrappingLabelWithString: NSLocalizedString(

                    "Full duplicate copies VM files and disks. Configuration only copies hardware settings and required shader files without attached media.",

                    comment: ""
                )
            )

            modeDescription.frame = NSRect(

                x: 0,

                y: 0,

                width: 360,

                height: 48
            )

            modeDescription.font =
                .systemFont(ofSize: 11)

            modeDescription.textColor =
                .secondaryLabelColor

            accessory.addSubview(nameLabel)

            accessory.addSubview(nameField)

            accessory.addSubview(modeLabel)

            accessory.addSubview(modeControl)

            accessory.addSubview(modeDescription)

            alert.accessoryView = accessory

            alert.addButton(

                withTitle: NSLocalizedString(

                    "Duplicate",

                    comment: ""
                )
            )

            alert.addButton(

                withTitle: NSLocalizedString(

                    "Cancel",

                    comment: ""
                )
            )

            alert.window.initialFirstResponder =
                nameField

            guard alert.runModal() ==
                    .alertFirstButtonReturn else {

                return
            }

            let newName = nameField.stringValue
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )

            guard !newName.isEmpty,

                newName.count <= nameTextFieldMaxLimit,

                !newName.unicodeScalars.contains(where: {

                    CharacterSet.controlCharacters
                        .contains($0)

                }) else {

                throw vmManagementFailure(
                    "Enter a valid virtual machine name of up to 32 characters."
                )
            }

            guard !vmList.contains(where: {

                ($0.name ?? "")
                    .precomposedStringWithCanonicalMapping
                    .caseInsensitiveCompare(
                        newName.precomposedStringWithCanonicalMapping
                    ) == .orderedSame

            }) else {

                throw vmManagementFailure(
                    "A virtual machine with this name already exists."
                )
            }

            let mode: VMStorageRelocationPlan.DuplicationMode =

                modeControl.selectedSegment == 1

                    ? .configurationOnly

                    : .full

            try duplicateRegisteredVM(

                target: target,

                newName: newName,

                mode: mode
            )

            vmsTableView.reloadData()

            if !vmList.isEmpty {

                reselectTableRow(
                    row: vmList.count - 1
                )
            }

        } catch {

            showVMManagementError(error)

            if vmFolderRecoveryRequired {

                NSApp.terminate(nil)

                return
            }

            vmsTableView.reloadData()

            if vmList.indices.contains(row) {

                reselectTableRow(row: row)
            }
        }
    }

    // Start VM process
    private func startVM(launchSettings: Bool = false) {
        #if DEBUG

        NSLog("MacBoxDev: VM launching remains disabled.")
        return

        #elseif MACBOX_RELEASE_TEST

        // Only launch virtual machines registered within
        // the permitted Release-Test laboratory.

        guard let selected = currentSelectedVM,

            vmList.indices.contains(selected),

            let registeredPath = vmList[selected].path,

            registeredPath.hasPrefix("/") else {

            NSLog(
                "MacBoxReleaseTest: No valid VM selected."
            )

            return
        }

        let selectedVM = vmList[selected]

        let actualVM = URL(
            fileURLWithPath: registeredPath,
            isDirectory: true
        ).standardizedFileURL

        let configuration = actualVM.appendingPathComponent(
            "86box.cfg"
        )

        guard isSafeReleaseTestVMDirectory(actualVM),

            configuration.path ==
                configuration.resolvingSymlinksInPath().path,

            let configAttributes =
                try? fileManager.attributesOfItem(
                    atPath: configuration.path
                ),

            configAttributes[.type] as? FileAttributeType ==
                .typeRegular else {

            NSLog(
                "MacBoxReleaseTest: VM launch blocked outside laboratory or configuration is unsafe."
            )

            return
        }

        NSLog(
            "MacBoxReleaseTest: Permitting isolated test VM launch: %@",
            selectedVM.name ?? actualVM.lastPathComponent
        )

        #endif

        if currentSelectedVM != nil {
            let process = Process()

            let vmName = (vmList[currentSelectedVM ?? 0]).name ?? "86Box - MacBoxVM"
            // Set default path for new VMs
            var defaultPath = homeDirURL
            if #available(macOS 13.0, *) {
                defaultPath = homeDirURL.appending(component: "/\(vmName)")
            } else {
                // Fallback on earlier versions
                defaultPath = homeDirURL.appendingPathComponent("/\(vmName)")
            }
            let vmPath = (vmList[currentSelectedVM ?? 0]).path ?? defaultPath.path


            // Resolve the exact emulator application to launch.
            // Preserve the existing selection priority:
            // per-VM custom, MacBox configured, then registered app.

            var selectedEmulatorURL =
                versionInfoObject.emulatorCustomUrl ??
                versionInfoObject.emulatorAutoUrl

            if let customAppPath =
                vmList[currentSelectedVM ?? 0].appPath,
               !customAppPath.isEmpty {

                if fileManager.fileExists(atPath: customAppPath) {
                    selectedEmulatorURL = URL(
                        fileURLWithPath: customAppPath,
                        isDirectory: true
                    )
                } else {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText =
                        "Selected 86Box application not found"
                    alert.informativeText = """
                    The custom 86Box application for this VM could not be found.

                    MacBox will try the configured default emulator instead.
                    """
                    alert.addButton(withTitle: "OK")
                    alert.runModal()
                }
            }

            // Resolve a registered emulator only if no explicit
            // application has been selected.
            if selectedEmulatorURL == nil {
                selectedEmulatorURL =
                    NSWorkspace.shared.urlForApplication(
                        withBundleIdentifier: "net.86Box.86Box"
                    )
            }

            #if MACBOX_RELEASE_TEST

            // Compatibility tests must use our isolated 86Box.
            // Never fall back to the user's normal installation.
            let isolatedEmulator = fileManager
                .homeDirectoryForCurrentUser
                .appendingPathComponent(
                    "MacBox-ReleaseTest/86Box.app",
                    isDirectory: true
                ).standardizedFileURL

            guard isolatedEmulator.path ==
                    isolatedEmulator.resolvingSymlinksInPath().path,
                  let emulatorBundle = Bundle(
                    url: isolatedEmulator
                  ),
                  emulatorBundle.bundleIdentifier ==
                    "net.86Box.86Box" else {

                NSLog(
                    "MacBoxReleaseTest: Isolated 86Box is missing or unsafe."
                )
                return
            }

            selectedEmulatorURL = isolatedEmulator

            #endif

            guard let emulatorURL = selectedEmulatorURL else {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "86Box application not found"
                alert.informativeText = """
                MacBox could not locate a usable 86Box application.

                Install 86Box or select its application in MacBox preferences.
                """
                alert.addButton(withTitle: "OK")
                alert.runModal()
                return
            }

            // Verify the actual application before launching it.
            // Do not fall back to a different application if this
            // selected application fails integrity verification.
            let vmAppVersion: String

            do {
                let verified = try EmulatorIntegrity.verify(
                    emulatorURL
                )
                vmAppVersion = verified.url.path
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "86Box launch blocked"
                alert.informativeText = """
                The selected 86Box application failed verification.

                \(emulatorURL.path)

                \(error.localizedDescription)

                No virtual machine has been launched.
                """
                alert.addButton(withTitle: "OK")
                alert.runModal()
                return
            }

            // Always launch the verified explicit application path.
            // Never use -b, which would let macOS choose another app.
            let vmAppArg = "-a"

            // Check fullscreen option
            let vmFullScreen = vmList[currentSelectedVM ?? 0].fullScreen ?? false

            // Set process arguments
            let argsString: String = "--args"
            let args:[String] = launchSettings ?
            ["-n", "-W", vmAppArg,vmAppVersion,argsString,"-P","\(vmPath)","-S"] :
            vmFullScreen ?
            ["-n", "-W", vmAppArg,vmAppVersion,argsString,"-P","\(vmPath)","-V",vmName, "-F"] :
            ["-n", "-W", vmAppArg,vmAppVersion,argsString,"-P","\(vmPath)","-V",vmName]
            process.arguments = args

            process.executableURL = URL(fileURLWithPath:"/usr/bin/open")

            // Run the process
            do{
                try process.run()
                // Process is running
                if !launchSettings && currentSelectedVM != nil {
                    let vmProcess = RunningVMProcess(vmProcessID: process.processIdentifier, vmRowNumber: currentSelectedVM ?? 0)
                    currentRunningVM.append(vmProcess)
                }
                let lastSelectedRow = currentSelectedVM
                vmsTableView.reloadData()

                // Re-select previously selected row
                reselectTableRow(row: lastSelectedRow)

                // Wait for process to end
                Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { (timer) in
                    if !process.isRunning {
                        // Process is terminated, invalidate timer
                        timer.invalidate()

                        // Clear current running vm
                        self.currentRunningVM.removeAll(where:{ $0.vmProcessID == process.processIdentifier })

                        self.vmsTableView.reloadData()

                        // Re-select previously selected row
                        self.reselectTableRow(row: lastSelectedRow)
                    }
                }
            } catch {
                print("Error: \(error.localizedDescription)")
            }
        }
    }

    // Select table row and populate vm info
    private func selectTableRow(row: Int) {
        currentSelectedVM = row
        startVMButton.isEnabled = true
        vmAppVersionPopUpButton.isEnabled = true
        vmSettingsButton.isEnabled = true
        deleteVMButton.isEnabled = true

        // VM properties
        let vmName = vmList[row].name ?? "86Box - MacBoxVM"
        let vmDescription = vmList[row].description ?? ""
        let vmPath = vmList[row].path ?? ""
        currentVMPrinterPath = vmPath.appending("/printer")
        currentVMScreenShotsPath = vmPath.appending("/screenshots")
        currentVMConfigPath = vmPath.appending("/86box.cfg")

        // Set VM name and description text
        vmNameTextField.stringValue = vmName
        vmDescriptionTextView.string = vmDescription

        // Set VM specs
        setVMSpecs()

        // Check for custom app path
        if vmList[row].appPath != nil {
            vmAppVersionPopUpButton.selectItem(at: 1)
        }
        else {
            vmAppVersionPopUpButton.selectItem(at: 0)
        }
        setPopupOptionsMultiselection()

        // Set user defaults
        DispatchQueue.main.async {
            self.userDefaults.set(row, forKey: "lastSelectedVM")
        }
    }

    // Re-select previously selected row
    private func reselectTableRow(row: Int?) {
        let indexSet = IndexSet(integer: row ?? 0)

        vmsTableView.selectRowIndexes(indexSet, byExtendingSelection: false)
        vmsTableView.scrollRowToVisible(row ?? 0)
        selectTableRow(row: row ?? 0)
    }

    // Tableview cell 'Show in Finder' action
    @objc private func tableViewFindInFinderAction(_ sender: AnyObject) {
        if vmsTableView.clickedRow >= 0 {
            let vmPathURL = URL(fileURLWithPath: vmList[vmsTableView.clickedRow].path ?? "")
            NSWorkspace.shared.open(vmPathURL)
        }
    }

// MARK: - Release-Test VM management laboratory

#if MACBOX_RELEASE_TEST

private var releaseTestVMRoot: URL {

    fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent(
            "MacBox-ReleaseTest",
            isDirectory: true
        ).standardizedFileURL
}

private var releaseTestVMManagementLab: URL {

    releaseTestVMRoot.appendingPathComponent(
        "VM-Management-Lab",
        isDirectory: true
    )
}

private func isSafeReleaseTestDirectory(
    _ url: URL
) -> Bool {

    guard url.path ==
            url.resolvingSymlinksInPath().path,

          let attributes = try? fileManager.attributesOfItem(
            atPath: url.path
          ),

          attributes[.type] as? FileAttributeType ==
            .typeDirectory else {

        return false
    }

    return true
}

private func validateReleaseTestVMRoot() -> Bool {

    let root = releaseTestVMRoot

    return homeDirURL.standardizedFileURL.path == root.path
        && isSafeReleaseTestDirectory(root)
}

private func isSafeReleaseTestVMDirectory(
    _ url: URL
) -> Bool {

    guard validateReleaseTestVMRoot(),

          isSafeReleaseTestDirectory(url) else {

        return false
    }

    let compatibilityVM = releaseTestVMRoot
        .appendingPathComponent(
            "MacBox Compatibility Test",
            isDirectory: true
        )

    let isCompatibilityVM =
        url.path == compatibilityVM.path

    let isManagementVM =
        url.deletingLastPathComponent()
            .standardizedFileURL.path ==
        releaseTestVMManagementLab.path

        && isSafeReleaseTestDirectory(
            releaseTestVMManagementLab
        )

    guard isCompatibilityVM || isManagementVM else {

        return false
    }

    // Reject symbolic links and unexpected file types
    // within the disposable test VM directory.

    var enumerationFailed = false

    guard let enumerator = fileManager.enumerator(
        at: url,
        includingPropertiesForKeys: [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey
        ],
        options: [],
        errorHandler: { _, _ in

            enumerationFailed = true

            return false
        }
    ) else {

        return false
    }

    for case let child as URL in enumerator {

        guard let values = try? child.resourceValues(
            forKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey
            ]
        ),

        values.isSymbolicLink == false,

        values.isDirectory == true ||
            values.isRegularFile == true else {

            return false
        }
    }

    return !enumerationFailed
}

private func createReleaseTestVMDirectory() throws -> URL {

    guard validateReleaseTestVMRoot() else {

        throw vmManagementFailure(
            "The Release-Test storage location is unsafe."
        )
    }

    let lab = releaseTestVMManagementLab

    if !fileManager.fileExists(atPath: lab.path) {

        try fileManager.createDirectory(
            at: lab,
            withIntermediateDirectories: false
        )
    }

    guard isSafeReleaseTestDirectory(lab) else {

        throw vmManagementFailure(
            "The VM management laboratory is unsafe."
        )
    }

    // Use a unique directory name rather than deriving
    // a filesystem path from the VM's display name.

    let destination = lab.appendingPathComponent(
        "VM-" + UUID().uuidString,
        isDirectory: true
    )

    try fileManager.createDirectory(
        at: destination,
        withIntermediateDirectories: false
    )

    guard isSafeReleaseTestVMDirectory(destination) else {

        throw vmManagementFailure(
            "The new test VM directory could not be validated."
        )
    }

    return destination
}

#endif

// MARK: - VM display name management

private func vmManagementFailure(
    _ message: String
) -> NSError {

    NSError(
        domain: "MacBox.VMManagement",
        code: 1,
        userInfo: [
            NSLocalizedDescriptionKey: message
        ]
    )
}

private func showVMManagementError(
    _ error: Error
) {

    let alert = NSAlert()

    alert.alertStyle = .warning

    alert.messageText = NSLocalizedString(
        "Unable to complete VM operation",
        comment: ""
    )

    alert.informativeText = error.localizedDescription

    alert.addButton(
        withTitle: NSLocalizedString(
            "OK",
            comment: ""
        )
    )

    alert.runModal()
}

private func vmRenameTarget(
    row: Int
) throws -> VMRenameTarget {

    guard vmList.indices.contains(row),

          let path = vmList[row].path,

          !path.isEmpty else {

        throw vmManagementFailure(
            "The virtual machine is no longer available."
        )
    }

    guard vmList.filter({
        $0.path == path
    }).count == 1 else {

        throw vmManagementFailure(
            "The virtual machine does not have a unique registered path."
        )
    }

    return VMRenameTarget(
        row: row,
        path: path,
        name: vmList[row].name
    )
}

private func ensureVMRenameIsAllowed() throws {

    guard !storageRelocationInProgress,

          !storageRecoveryRequired else {

        throw vmManagementFailure(
            "Complete the current storage operation before renaming a virtual machine."
        )
    }

    guard currentRunningVM.isEmpty else {

        throw vmManagementFailure(
            "Close all running virtual machines before renaming."
        )
    }
}

private func renameVM(
    target: VMRenameTarget,
    proposedName: String
) throws {

    let currentTarget = try vmRenameTarget(
        row: target.row
    )

    guard currentTarget.path == target.path,

          currentTarget.name == target.name else {

        throw vmManagementFailure(
            "The virtual machine changed while the rename operation was open. Please try again."
        )
    }

    // An unchanged name requires no configuration write.

    if proposedName == (target.name ?? "86Box - MacBoxVM") {
        return
    }

    try ensureVMRenameIsAllowed()

    let newName = proposedName.trimmingCharacters(
        in: .whitespacesAndNewlines
    )

    guard !newName.isEmpty else {

        throw vmManagementFailure(
            "The virtual machine name cannot be empty."
        )
    }

    guard newName.count <= nameTextFieldMaxLimit else {

        throw vmManagementFailure(
            "The virtual machine name cannot exceed \(nameTextFieldMaxLimit) characters."
        )
    }

    guard !newName.unicodeScalars.contains(where: {
        CharacterSet.controlCharacters.contains($0)
    }) else {

        throw vmManagementFailure(
            "The virtual machine name cannot contain control characters."
        )
    }

    if newName == target.name {
        return
    }

    // Preserve every VM property except its display name.

    var candidate = vmList

    candidate[target.row].name = newName

    // Persist first. Do not modify the live VM list
    // unless the configuration write succeeds.

    try persistVMList(candidate)

    vmList = candidate

    NSLog(
        "MacBox: Virtual machine display name changed from %@ to %@.",
        target.name ?? "",
        newName
    )
}

private func restoreVMNameField() {

    guard let row = currentSelectedVM,

          vmList.indices.contains(row) else {

        vmNameTextField.stringValue = ""

        return
    }

    vmNameTextField.stringValue =
        vmList[row].name ?? "86Box - MacBoxVM"
}

// Tableview cell 'Rename' action

@objc private func tableViewRenameAction(
    _ sender: AnyObject
) {

    let row = vmsTableView.clickedRow

    guard vmList.indices.contains(row) else {
        return
    }

    do {

        try ensureVMRenameIsAllowed()

        // Finish any existing field editing before
        // capturing the VM's current registration.

        if let window = view.window {

            guard window.makeFirstResponder(nil) else {
                return
            }
        }

        let target = try vmRenameTarget(row: row)

        let alert = NSAlert()

        alert.alertStyle = .informational

        alert.messageText = NSLocalizedString(
            "Rename Virtual Machine",
            comment: ""
        )

        alert.informativeText = NSLocalizedString(
            "Enter a new display name. The virtual machine's files and storage location will remain unchanged.",
            comment: ""
        )

        let nameField = NSTextField(
            frame: NSRect(
                x: 0,
                y: 0,
                width: 320,
                height: 24
            )
        )

        nameField.stringValue =
            target.name ?? "86Box - MacBoxVM"

        nameField.placeholderString = NSLocalizedString(
            "Virtual machine name",
            comment: ""
        )

        alert.accessoryView = nameField

        alert.addButton(
            withTitle: NSLocalizedString(
                "Rename",
                comment: ""
            )
        )

        alert.addButton(
            withTitle: NSLocalizedString(
                "Cancel",
                comment: ""
            )
        )

        alert.window.initialFirstResponder = nameField

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        try renameVM(
            target: target,
            proposedName: nameField.stringValue
        )

        vmsTableView.reloadData()

        reselectTableRow(row: target.row)

    } catch {

        showVMManagementError(error)
    }
}

// MARK: - VM folder rename management

private var vmFolderRecoveryRequired = false

private var usesVMFolderManagementLab: Bool {

    #if MACBOX_RELEASE_TEST

    return true

    #else

    return false

    #endif
}

private func vmFolderRenameRecordURL() throws -> URL {

    let support = try fileManager.url(

        for: .applicationSupportDirectory,

        in: .userDomainMask,

        appropriateFor: nil,

        create: true
    )

    // Never share transaction journals between
    // production and Release-Test.

    #if MACBOX_RELEASE_TEST

    let identifier =
        "io.github.settloe99.MacBoxReleaseTest"

    #elseif DEBUG

    let identifier =
        "io.github.settloe99.MacBoxDev"

    #else

    let identifier =
        "io.github.settloe99.MacBox"

    #endif

    let directory = support

        .appendingPathComponent(
            identifier,
            isDirectory: true
        )

        .appendingPathComponent(
            "VMFolderRename",
            isDirectory: true
        )

        .standardizedFileURL

    guard directory.path ==
            directory.resolvingSymlinksInPath().path else {

        throw vmManagementFailure(
            "The VM folder rename state directory is unsafe."
        )
    }

    try fileManager.createDirectory(

        at: directory,

        withIntermediateDirectories: true,

        attributes: [
            .posixPermissions: 0o700
        ]
    )

    guard directory.path ==
            directory.resolvingSymlinksInPath().path,

          let attributes =
            try? fileManager.attributesOfItem(
                atPath: directory.path
            ),

          attributes[.type] as? FileAttributeType ==
            .typeDirectory else {

        throw vmManagementFailure(
            "The VM folder rename state directory could not be validated."
        )
    }

    return directory.appendingPathComponent(
        "Pending.json"
    )
}

private func vmDuplicationRecordURL() throws -> URL {

    try vmFolderRenameRecordURL()
        .deletingLastPathComponent()
        .appendingPathComponent(
            "PendingDuplication.json"
        )
}

private func recoverVMFolderRenameAtStartup() -> Bool {

    #if DEBUG || MACBOX_STORAGE_UI_TEST

    return true

    #else

    do {

        let recordURL =
            try vmFolderRenameRecordURL()

        let duplicationRecordURL =
            try vmDuplicationRecordURL()

        let renamePending =
            try VMStorageRelocationPlan
                .hasPendingVMFolderRename(

                    recordURL: recordURL
                )

        let duplicationPending =
            try VMStorageRelocationPlan
                .hasPendingVMDuplication(

                    recordURL: duplicationRecordURL
                )

        guard renamePending || duplicationPending else {

            return true
        }

        // These operations must never overlap.

        guard !(renamePending && duplicationPending) else {

            throw vmManagementFailure(
                "Multiple VM management transactions require recovery. No automatic changes have been made."
            )
        }

        // Recovery must not modify storage while
        // another emulator or MacBox is running.

        try ensureStorageRelocationIsIdle()

        #if MACBOX_RELEASE_TEST

        guard validateReleaseTestVMRoot() else {

            throw vmManagementFailure(
                "Release-Test folder rename recovery is outside the isolated laboratory."
            )
        }

        #endif

        if renamePending {

            try VMStorageRelocationPlan
                .recoverVMFolderRename(

                    library: homeDirURL,

                    recordURL: recordURL,

                    managementLab:
                        usesVMFolderManagementLab
                )

            NSLog(
                "MacBox: VM folder rename startup recovery completed."
            )
        }

        if duplicationPending {

            try VMStorageRelocationPlan
                .recoverVMDuplication(

                    library: homeDirURL,

                    recordURL: duplicationRecordURL,

                    managementLab:
                        usesVMFolderManagementLab
                )

            NSLog(
                "MacBox: VM duplication startup recovery completed."
            )
        }

        return true

    } catch {

        vmFolderRecoveryRequired = true

        storageRecoveryRequired = true

        let alert = NSAlert()

        alert.alertStyle = .critical

        alert.messageText =
            "VM management recovery required"

        alert.informativeText =
            error.localizedDescription +
            "\n\nMacBox will close without opening the VM library."

        alert.addButton(withTitle: "OK")

        alert.runModal()

        return false
    }

    #endif
}

private func ensureVMFolderRenameIsAllowed(
    target: VMRenameTarget
) throws {

    #if DEBUG || MACBOX_STORAGE_UI_TEST

    throw vmManagementFailure(
        "VM folder renaming is unavailable in this test configuration."
    )

    #else

    guard !vmFolderRecoveryRequired else {

        throw vmManagementFailure(
            "An interrupted VM folder rename requires recovery."
        )
    }

    try ensureVMRenameIsAllowed()

    try ensureStorageRelocationIsIdle()

    let current = try vmRenameTarget(
        row: target.row
    )

    guard current.path == target.path,

          current.name == target.name,

          target.path.hasPrefix("/") else {

        throw vmManagementFailure(
            "The virtual machine changed while the folder rename was open."
        )
    }

    let source = URL(

        fileURLWithPath: target.path,

        isDirectory: true

    ).standardizedFileURL

    #if MACBOX_RELEASE_TEST

    guard isSafeReleaseTestVMDirectory(source),

          source.deletingLastPathComponent()
            .standardizedFileURL.path ==
            releaseTestVMManagementLab.path else {

        throw vmManagementFailure(
            "Only disposable VMs inside VM-Management-Lab can have their folders renamed in Release-Test."
        )
    }

    #else

    guard source.deletingLastPathComponent()
            .standardizedFileURL.path ==
            homeDirURL.standardizedFileURL.path else {

        throw vmManagementFailure(
            "Only VM folders directly inside the configured MacBox storage directory can be renamed."
        )
    }

    #endif

    #endif
}

private func renameRegisteredVMFolder(
    target: VMRenameTarget,
    newName: String
) throws {

    try ensureVMFolderRenameIsAllowed(
        target: target
    )

    let source = URL(

        fileURLWithPath: target.path,

        isDirectory: true

    ).standardizedFileURL

    // An unchanged folder name requires no
    // transaction or configuration write.

    if newName == source.lastPathComponent {

        return
    }

    let expectedDestination = source

        .deletingLastPathComponent()

        .appendingPathComponent(
            newName,
            isDirectory: true
        )

    let recordURL =
        try vmFolderRenameRecordURL()

    do {

        let candidate =
            try VMStorageRelocationPlan
                .renameVMFolder(

                    library: homeDirURL,

                    vms: vmList,

                    row: target.row,

                    newName: newName,

                    recordURL: recordURL,

                    managementLab:
                        usesVMFolderManagementLab
                )

        vmList = candidate

    } catch {

        let operationError = error

        // A failed transaction may already have
        // renamed the directory or committed the
        // updated registry. Recover before continuing.

        do {

            if try VMStorageRelocationPlan
                .hasPendingVMFolderRename(

                    recordURL: recordURL

                ) {

                try VMStorageRelocationPlan
                    .recoverVMFolderRename(

                        library: homeDirURL,

                        recordURL: recordURL,

                        managementLab:
                            usesVMFolderManagementLab
                    )

                let registryURL =
                    homeDirURL.appendingPathComponent(
                        "Config"
                    )

                let recoveredVMs =
                    try JSONDecoder().decode(

                        [VM].self,

                        from: Data(
                            contentsOf: registryURL
                        )
                    )

                vmList = recoveredVMs

                // The transaction may have committed
                // successfully before a cleanup error.

                if recoveredVMs.indices.contains(
                    target.row
                ),

                recoveredVMs[target.row].path ==
                    expectedDestination.path {

                    NSLog(
                        "MacBox: VM folder rename completed through recovery."
                    )

                    return
                }
            }

        } catch {

            vmFolderRecoveryRequired = true

            storageRecoveryRequired = true

            throw vmManagementFailure(

                "Automatic VM folder rename recovery failed: " +

                error.localizedDescription +

                "\n\nMacBox must close to protect the VM library."
            )
        }

        throw operationError
    }

    NSLog(

        "MacBox: VM folder renamed from %@ to %@.",

        source.path,

        expectedDestination.path
    )
}

// Tableview cell 'Rename VM Folder' action

@objc private func tableViewRenameFolderAction(
    _ sender: AnyObject
) {

    let row = vmsTableView.clickedRow

    guard vmList.indices.contains(row) else {

        return
    }

    do {

        // Finish any active details-panel editing.

        if let window = view.window {

            guard window.makeFirstResponder(nil) else {

                return
            }
        }

        let target = try vmRenameTarget(
            row: row
        )

        try ensureVMFolderRenameIsAllowed(
            target: target
        )

        let source = URL(

            fileURLWithPath: target.path,

            isDirectory: true

        ).standardizedFileURL

        let alert = NSAlert()

        alert.alertStyle = .informational

        alert.messageText = NSLocalizedString(

            "Rename VM Folder",

            comment: ""
        )

        alert.informativeText = """

        Enter a new folder name for \(target.name ?? "this virtual machine").

        The display name will remain unchanged. Internal media and shader references will be updated automatically.
        """

        let nameField = NSTextField(

            frame: NSRect(

                x: 0,

                y: 0,

                width: 360,

                height: 24
            )
        )

        nameField.stringValue =
            source.lastPathComponent

        nameField.placeholderString =
            NSLocalizedString(

                "VM folder name",

                comment: ""
            )

        alert.accessoryView = nameField

        alert.addButton(

            withTitle: NSLocalizedString(

                "Rename",

                comment: ""
            )
        )

        alert.addButton(

            withTitle: NSLocalizedString(

                "Cancel",

                comment: ""
            )
        )

        alert.window.initialFirstResponder =
            nameField

        guard alert.runModal() ==
                .alertFirstButtonReturn else {

            return
        }

        try renameRegisteredVMFolder(

            target: target,

            newName: nameField.stringValue
        )

        vmsTableView.reloadData()

        if vmList.indices.contains(row) {

            reselectTableRow(row: row)
        }

    } catch {

        showVMManagementError(error)

        if vmFolderRecoveryRequired {

            NSApp.terminate(nil)

            return
        }

        vmsTableView.reloadData()

        if vmList.indices.contains(row) {

            reselectTableRow(row: row)
        }
    }
}

// Tableview cell 'Duplicate' action
    @objc private func tableViewDuplicateAction(_ sender: AnyObject) {
        if vmsTableView.clickedRow >= 0 {
            copyVM(row: vmsTableView.clickedRow)
        }
    }

    // Tableview cell double click action
    @objc private func tableViewDoubleClickAction(_ sender: AnyObject) {
        if vmsTableView.clickedRow >= 0 {
            startVM()
        }
    }

    // Set all VM paths
    private func setAllVMPaths(vmPath: String) {
        let printerPath = vmPath.appending("/printer")
        let screenshotsPath = vmPath.appending("/screenshots")
        let diskPath = vmPath.appending("/disks")
        let shaderPath = vmPath.appending("/shaders")

        // Create printer folder if it doesn't already exist
        if !fileManager.fileExists(atPath: printerPath) {
            do {
                try fileManager.createDirectory(atPath: printerPath, withIntermediateDirectories: true)
            } catch {
                print("Error: \(error.localizedDescription)")
            }
        }

        // Create screenshots folder if it doesn't already exist
        if !fileManager.fileExists(atPath: screenshotsPath) {
            do {
                try fileManager.createDirectory(atPath: screenshotsPath, withIntermediateDirectories: true)
            } catch {
                print("Error: \(error.localizedDescription)")
            }
        }

        // Create disk folder if it doesn't already exist
        if !fileManager.fileExists(atPath: diskPath) {
            do {
                try fileManager.createDirectory(atPath: diskPath, withIntermediateDirectories: true)
            } catch {
                print("Error: \(error.localizedDescription)")
            }
        }

        // Create shader folder if it doesn't already exist
        if !fileManager.fileExists(atPath: shaderPath) {
            do {
                try fileManager.createDirectory(atPath: shaderPath, withIntermediateDirectories: true)
            } catch {
                print("Error: \(error.localizedDescription)")
            }
        }
    }

    // Set current VM specs
    private func setVMSpecs() {
        if currentVMConfigPath != nil {
            if fileManager.fileExists(atPath: currentVMConfigPath ?? "") {
                // Parse config file and return string values
                let specsParser = SpecsParser()
                let parsedSpecs = specsParser.parseVMConfigFile(vmConfigPath: currentVMConfigPath ?? "")
                // Set specs strings
                vmSpecMachine.stringValue = parsedSpecs.machine
                vmSpecCPU.stringValue = parsedSpecs.cpu
                vmSpecRAM.stringValue = parsedSpecs.ram
                vmSpecHDD.stringValue = parsedSpecs.hdd

                // Define machine logo
                if let machineLogo = vmList[currentSelectedVM ?? 0].logo {
                    vmSpecMachineLogo.image = NSImage(named: machineLogo)
                }
                else {
                    // Check for used machine name and set a logo by default
                    switch vmSpecMachine.stringValue {
                    case _ where vmSpecMachine.stringValue.hasPrefix("IBM"):
                        vmSpecMachineLogo.image = NSImage(named: "IBM_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("Compaq"):
                        vmSpecMachineLogo.image = NSImage(named: "Compaq_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("Amstrad"):
                        vmSpecMachineLogo.image = NSImage(named: "Amstrad_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("Commodore"):
                        vmSpecMachineLogo.image = NSImage(named: "Commodore_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("Epson"):
                        vmSpecMachineLogo.image = NSImage(named: "Epson_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("NEC"):
                        vmSpecMachineLogo.image = NSImage(named: "NEC_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("Packard Bell"):
                        vmSpecMachineLogo.image = NSImage(named: "Pb_logo")
                    case _ where vmSpecMachine.stringValue.hasPrefix("Tandy"):
                        vmSpecMachineLogo.image = NSImage(named: "Tandy_logo")
                    default:
                        // No machine logo
                        vmSpecMachineLogo.image = nil
                    }
                }
            }
            else {
                vmSpecMachine.stringValue = "-"
                vmSpecCPU.stringValue = "-"
                vmSpecRAM.stringValue = "-"
                vmSpecHDD.stringValue = "-"
                vmSpecMachineLogo.image = nil
            }
        }
    }

    // Set the Start button popup options multiselection
    private func setPopupOptionsMultiselection() {
        if let selectedVM = currentSelectedVM {
            if vmList[selectedVM].appPath == nil {
                vmAppVersionPopUpButton.selectItem(at: 0)
            }
            else {
                vmAppVersionPopUpButton.selectItem(at: 1)
            }

            if vmList[selectedVM].fullScreen != nil && vmList[selectedVM].fullScreen! {
                vmAppVersionPopUpButton.itemArray[3].state = .on
            }
            else {
                vmAppVersionPopUpButton.itemArray[3].state = .off
            }
        }
    }

// ------------------------------------
// IBActions
// ------------------------------------

    // Start VM button action
    @IBAction func startVMButtonAction(_ sender: NSButton) {
        startVM()
    }

    // VM settings button action
    @IBAction func vmSettingsButtonAction(_ sender: NSButton) {
        startVM(launchSettings: true)
    }

    // Delete VM button action
    @IBAction func deleteVMButtonAction(_ sender: NSButton) {
        deleteVM()
    }

    // Add VM toolbar button action
    @IBAction func addVMButtonAction(_ sender: Any) {
        if let addVMTabViewVC = self.storyboard?.instantiateController(withIdentifier: "AddVMVC") as? NSTabViewController {
            self.presentAsModalWindow(addVMTabViewVC)
        }

        // Deselect the toolbar button after action
        if let senderButton = sender as? NSToolbarItem {
            senderButton.toolbar?.selectedItemIdentifier = nil
        }
    }

    // Print tray toolbar button action
    @IBAction func printTrayButtonAction(_ sender: Any) {
        if currentVMPrinterPath != nil {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: String(currentVMPrinterPath ?? ""))
        }

        // Deselect the toolbar button after action
        if let senderButton = sender as? NSToolbarItem {
            senderButton.toolbar?.selectedItemIdentifier = nil
        }
    }

    // Screenshots toolbar button action
    @IBAction func screenshotsButtonAction(_ sender: Any) {
        if currentVMScreenShotsPath != nil {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: String(currentVMScreenShotsPath ?? ""))
        }

        // Deselect the toolbar button after action
        if let senderButton = sender as? NSToolbarItem {
            senderButton.toolbar?.selectedItemIdentifier = nil
        }
    }

    // Settings button action
    @IBAction func showSettingsWindow(_ sender: Any?) {
        self.performSegue(withIdentifier: "showSettingsVC", sender: sender)
    }

    // Open the Jenkins url
    @IBAction func versionStatusButtonAction(_ sender: NSButton) {
        self.performSegue(withIdentifier: "showVersionManagerVC", sender: sender)
    }

    // Select 86Box version for the selected vm
    @IBAction func vmAppVersionPopUpButtonAction(_ sender: NSPopUpButton) {
        if sender.selectedItem?.identifier == NSUserInterfaceItemIdentifier(rawValue: "defaultAppId") {
            if let selectedVM = currentSelectedVM {
                // Default is nil: uses app bundle identifier
                vmList[selectedVM].appPath = nil
                // Update config file
                writeConfigFile()
            }
        }
        else if sender.selectedItem?.identifier == NSUserInterfaceItemIdentifier(rawValue: "customAppId") {
            // Open the file picker
            let filePickerPanel = NSOpenPanel()

            filePickerPanel.allowsMultipleSelection = false
            filePickerPanel.canChooseDirectories = false
            filePickerPanel.canChooseFiles = true
            filePickerPanel.allowedFileTypes = ["app"]

            if filePickerPanel.runModal() == .OK {
                if let appURL = filePickerPanel.url {
                    if let selectedVM = currentSelectedVM {
                        // Set custom app path
                        vmList[selectedVM].appPath = appURL.path
                        // Update config file
                        writeConfigFile()
                    }
                }
            }
            else {
                // Reset selection
                if let selectedVM = currentSelectedVM {
                    if vmList[selectedVM].appPath == nil {
                        vmAppVersionPopUpButton.selectItem(at: 0)
                    }
                }
            }
        }
        else {
            // Set start in full screen option
            if let selectedVM = currentSelectedVM {
                vmList[selectedVM].fullScreen = !(vmList[selectedVM].fullScreen ?? false);
                // Update config file
                writeConfigFile()
            }
        }

        // Set popup options multiselection
        setPopupOptionsMultiselection()
    }

// ------------------------------------
// Segue handling
// ------------------------------------
    override func prepare(for segue: NSStoryboardSegue, sender: Any?) {
        if segue.identifier == "showVersionManagerVC" {
            // Version Manager
            if let versionManagerVC = segue.destinationController as? VersionManagerViewController {
                versionManagerVC.emulatorAppVer = emulatorAppVer
                versionManagerVC.emulatorBuildVer = emulatorBuildVer

                if versionInfoObject.emulatorUpdateChannel == "stable" {
                    versionManagerVC.isStableChannel = true
                }
            }
        }
    }
}

// ------------------------------------
// VM TableView Delegate and Datasource
// ------------------------------------
extension MainViewController: NSTableViewDelegate, NSTableViewDataSource {

    // Return number of cells for vm table view
    func numberOfRows(in tableView: NSTableView) -> Int {
        return vmList.count
    }

    // Populate cells based on vmList data
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let vmObject = vmList[row]
        let cell = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier(rawValue: "textCellID"), owner: self) as? NSTableCellView
        cell?.textField?.stringValue = vmObject.name ?? "No Name"
        if let imageView = cell?.subviews.first as? NSImageView {
            if currentRunningVM.contains(where: { $0.vmRowNumber == row }) {
                imageView.image = NSImage(named: "pcon")
            }
            else {
                imageView.image = NSImage(named: "pc")
            }
        }
        return cell
    }

    // Handle cells selection
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        selectTableRow(row: row)

        return true
    }

    // Set drag and drop for table cells
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let indexSet = IndexSet(integer: row)
        vmsTableView.selectRowIndexes(indexSet, byExtendingSelection: false)
        selectTableRow(row: row)

        let item = NSPasteboardItem()
        item.setString(String(row), forType: self.dragDropType)
        return item
    }

    // Validate drag and drop behavior
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if dropOperation == .above {
            return .move
        }
        return []
    }

    // Handle post drag and drop behavior
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        var oldIndexes = [Int]()
        info.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { dragItem, _, _ in
            if let str = (dragItem.item as! NSPasteboardItem).string(forType: self.dragDropType), let index = Int(str) {
                oldIndexes.append(index)
            }
        }

        var oldIndexOffset = 0
        var newIndexOffset = 0

        // Update table view cells and vmlist data
        tableView.beginUpdates()
        for oldIndex in oldIndexes {
            if oldIndex < row {
                // Re-arrange vmList
                let vm = vmList.remove(at: oldIndex + oldIndexOffset)
                vmList.insert(vm, at: row - 1)
                // Move and animate table view cell
                tableView.moveRow(at: oldIndex + oldIndexOffset, to: row - 1)
                currentSelectedVM = row - 1
                oldIndexOffset -= 1
            }
            else {
                // Re-arrange vmList
                let vm = vmList.remove(at: oldIndex)
                vmList.insert(vm, at: row + newIndexOffset)
                // Move and animate table view cell
                tableView.moveRow(at: oldIndex, to: row + newIndexOffset)
                currentSelectedVM = row + newIndexOffset
                newIndexOffset += 1
            }
        }
        tableView.endUpdates()

        // Update config file
        writeConfigFile()

        return true
    }

    // Disable events for table view
    func tableView(_ tableView: NSTableView, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool {
        return false
    }

    // Handle row deletions
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        if tableView.numberOfRows > 0 {
            currentSelectedVM = tableView.selectedRow
        } else {
            currentSelectedVM = nil
            resetVmInfoView()
        }
    }
}

// ------------------------------------
// TextField Delegate
// ------------------------------------
extension MainViewController: NSTextFieldDelegate {

    func controlTextDidBeginEditing(
        _ notification: Notification
    ) {

        guard let textField =
                notification.object as? NSTextField,

              textField === vmNameTextField else {
            return
        }

        vmNameEditTarget = nil

        guard let row = currentSelectedVM else {
            return
        }

        vmNameEditTarget = try? vmRenameTarget(
            row: row
        )
    }

    func controlTextDidEndEditing(
        _ notification: Notification
    ) {

        guard let textField =
                notification.object as? NSTextField,

              textField === vmNameTextField else {
            return
        }

        let target = vmNameEditTarget

        vmNameEditTarget = nil

        guard let target = target,

              currentSelectedVM == target.row else {

            // Do not apply an edit to another VM if
            // the selected row changed during editing.

            restoreVMNameField()

            return
        }

        let proposedName = textField.stringValue

        do {

            try renameVM(
                target: target,
                proposedName: proposedName
            )

            restoreVMNameField()

            vmsTableView.reloadData()

            reselectTableRow(row: target.row)

        } catch {

            restoreVMNameField()

            showVMManagementError(error)
        }
    }
}

// ------------------------------------
// TextView Delegate
// ------------------------------------
extension MainViewController: NSTextViewDelegate {
    func textDidEndEditing(_ notification: Notification) {
        if let textView = notification.object as? NSTextView {
            if textView.identifier == NSUserInterfaceItemIdentifier(rawValue: "vmDescriptionID") {
                if currentSelectedVM != nil {
                    // Update VM description
                    vmList[currentSelectedVM!].description = textView.string
                    writeConfigFile()
                }
            }
        }
    }
}

// ------------------------------------
// Table Menu Delegate
// ------------------------------------
extension MainViewController: NSMenuDelegate {

    func menuNeedsUpdate(_ menu: NSMenu) {

        menu.removeAllItems()

        // Append template management regardless of
        // whether a VM or an empty table area was clicked.

        defer {

            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }

            let manageTemplatesItem = NSMenuItem(

                title: NSLocalizedString(
                    "Manage Custom Templates…",
                    comment: ""
                ),

                action: #selector(
                    manageCustomTemplatesAction(_:)
                ),

                keyEquivalent: ""
            )

            manageTemplatesItem.target = self

            menu.addItem(manageTemplatesItem)
        }

        if vmList.indices.contains(vmsTableView.clickedRow) {

            // Right-clicked on a VM cell.

            menu.addItem(
                NSMenuItem(
                    title: NSLocalizedString(
                        "Show in Finder",
                        comment: ""
                    ),
                    action: #selector(
                        tableViewFindInFinderAction(_:)
                    ),
                    keyEquivalent: ""
                )
            )

            menu.addItem(.separator())

            let renameItem = NSMenuItem(
                title: NSLocalizedString(
                    "Rename…",
                    comment: ""
                ),
                action: #selector(
                    tableViewRenameAction(_:)
                ),
                keyEquivalent: ""
            )

            renameItem.target = self

            menu.addItem(renameItem)

            let renameFolderItem = NSMenuItem(

                title: NSLocalizedString(

                    "Rename VM Folder…",

                    comment: ""
                ),

                action: #selector(

                    tableViewRenameFolderAction(_:)

                ),

                keyEquivalent: ""
            )

            renameFolderItem.target = self

            menu.addItem(renameFolderItem)

            let duplicateItem = NSMenuItem(

                title: NSLocalizedString(

                    "Duplicate…",

                    comment: ""
                ),

                action: #selector(

                    tableViewDuplicateAction(_:)

                ),

                keyEquivalent: ""
            )

            duplicateItem.target = self

            menu.addItem(duplicateItem)

            let saveTemplateItem = NSMenuItem(

                title: NSLocalizedString(
                    "Save as Template…",
                    comment: ""
                ),

                action: #selector(
                    tableViewSaveAsTemplateAction(_:)
                ),

                keyEquivalent: ""
            )

            saveTemplateItem.target = self

            menu.addItem(saveTemplateItem)

        } else {

            // Right-clicked on an empty cell.

            menu.addItem(
                NSMenuItem(
                    title: NSLocalizedString(
                        "Add a Virtual Machine",
                        comment: ""
                    ),
                    action: #selector(
                        addVMButtonAction(_:)
                    ),
                    keyEquivalent: ""
                )
            )
        }
    }
}
