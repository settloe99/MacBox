import Foundation
import CryptoKit
import Darwin

struct VMStorageRelocationPlan {

    struct Item {
        let source: URL
        let destination: URL
    }

    let source: URL
    let destination: URL
    let items: [Item]
    let updatedVMs: [VM]

    private static func failure(_ message: String) -> NSError {
        NSError(
            domain: "MacBox.StorageRelocation",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: message
            ]
        )
    }

    // Use complete path components, not string prefixes.
    // Case-insensitive comparison deliberately errs on
    // the side of caution on case-sensitive volumes.
    private static func contains(
        _ root: URL,
        _ candidate: URL
    ) -> Bool {

        let parent = root.pathComponents
        let child = candidate.pathComponents

        guard child.count >= parent.count else {
            return false
        }

        return zip(parent, child).allSatisfy {
            $0.0.caseInsensitiveCompare($0.1) == .orderedSame
        }
    }

    private static func requireDirectory(
        _ url: URL
    ) throws {

        let fm = FileManager.default

        guard url.path ==
                url.resolvingSymlinksInPath().path,
              let attributes = try? fm.attributesOfItem(
                atPath: url.path
              ),
              attributes[.type] as? FileAttributeType ==
                .typeDirectory else {

            throw failure(
                "Missing or unsafe directory: \(url.path)"
            )
        }
    }

    // Construct a relocation plan without modifying any files.
    static func make(
        source: URL,
        destination: URL,
        vms: [VM]
    ) throws -> VMStorageRelocationPlan {

        let fm = FileManager.default

        let source = source.standardizedFileURL
        let destination = destination.standardizedFileURL

        try requireDirectory(source)
        try requireDirectory(destination)

        guard !contains(source, destination),
              !contains(destination, source) else {

            throw failure(
                "The storage locations must be separate directories."
            )
        }

        let destinationNames = try fm.contentsOfDirectory(
            atPath: destination.path
        )

        var reservedNames = Set(
            destinationNames.map { $0.lowercased() }
        )

        // Never overwrite another MacBox configuration.
        guard !reservedNames.contains("config") else {
            throw failure(
                "The destination already contains a Config file."
            )
        }

        reservedNames.insert("config")

        var items: [Item] = []
        var updatedVMs = vms
        var sourceNames = Set<String>()

        let retained = try retainedDirectoryNames(
            in: destination
        )

        for index in vms.indices {

            guard let path = vms[index].path,
                  path.hasPrefix("/") else {

                throw failure(
                    "A registered VM has an invalid storage path."
                )
            }

            let vmURL = URL(
                fileURLWithPath: path,
                isDirectory: true
            ).standardizedFileURL

            // External VMs remain registered but are not moved.
            if !contains(source, vmURL) {

                // Reject an apparently external path that
                // resolves through a link into managed storage.
                guard !contains(
                    source,
                    vmURL.resolvingSymlinksInPath()
                ) else {

                    throw failure(
                        "A VM uses an ambiguous storage path."
                    )
                }

                continue
            }

            // Only registered, direct-child VM directories
            // are eligible for relocation.
            guard vmURL.deletingLastPathComponent().path ==
                    source.path else {

                throw failure(
                    "Unsupported nested or ambiguous VM path: \(path)"
                )
            }

            try requireDirectory(vmURL)

            let configuration = vmURL.appendingPathComponent(
                "86box.cfg"
            )

            guard configuration.path ==
                    configuration.resolvingSymlinksInPath().path,
                  let attributes = try? fm.attributesOfItem(
                    atPath: configuration.path
                  ),
                  attributes[.type] as? FileAttributeType ==
                    .typeRegular else {

                throw failure(
                    "Registered VM configuration missing or unsafe: \(path)"
                )
            }

            let name = vmURL.lastPathComponent
            let collisionKey = name.lowercased()

            guard sourceNames.insert(collisionKey).inserted else {
                throw failure("Duplicate registered VM: \(name)")
            }

            var destinationName = name

            if reservedNames.contains(collisionKey) {

                // Only recorded recovery directories qualify
                // for alternative naming.
                guard retained.contains(name) else {

                    throw failure(
                        "Destination conflict: \(name)"
                    )
                }

                var number = 1

                repeat {
                    destinationName =
                        "\(name) (Relocated \(number))"
                    number += 1

                } while reservedNames.contains(
                    destinationName.lowercased()
                )
            }

            reservedNames.insert(
                destinationName.lowercased()
            )

            let newURL = destination.appendingPathComponent(
                destinationName,
                isDirectory: true
            )

            items.append(
                Item(
                    source: vmURL,
                    destination: newURL
                )
            )

            updatedVMs[index].path = newURL.path
        }

        return VMStorageRelocationPlan(
            source: source,
            destination: destination,
            items: items,
            updatedVMs: updatedVMs
        )
    }
}

extension VMStorageRelocationPlan {

    struct PreparedRelocation {
        let plan: VMStorageRelocationPlan
        let workspace: URL
    }

    // Prepare verified destination copies without modifying
    // the original VM library or its configuration.
    func prepareRelocation() throws -> PreparedRelocation {

        let fm = FileManager.default

        func fail(_ message: String) -> NSError {
            NSError(
                domain: "MacBox.StorageRelocation",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        let originalConfig = source.appendingPathComponent("Config")

        guard originalConfig.path ==
                originalConfig.resolvingSymlinksInPath().path,
              let attributes = try? fm.attributesOfItem(
                atPath: originalConfig.path
              ),
              attributes[.type] as? FileAttributeType ==
                .typeRegular else {
            throw fail("The original MacBox configuration is missing or unsafe.")
        }

        // Ensure that the saved configuration is readable before
        // preparing any replacement files.
        let configData = try Data(contentsOf: originalConfig)

        let originalVMs = try JSONDecoder().decode(
            [VM].self,
            from: configData
        )

        // Rebuild the plan from the saved configuration.
        // This detects changes since the original plan was created.
        let freshPlan = try Self.make(
            source: source,
            destination: destination,
            vms: originalVMs
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        guard try encoder.encode(freshPlan.updatedVMs) ==
                    encoder.encode(updatedVMs),
              freshPlan.items.map({ $0.source.path }) ==
                    items.map({ $0.source.path }) else {

            throw fail(
                "The VM configuration has changed. Please retry relocation."
            )
        }

        let workspace = destination.appendingPathComponent(
            ".MacBox-Relocation-\(UUID().uuidString)",
            isDirectory: true
        )

        try fm.createDirectory(
            at: workspace,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )

        do {

            // External VMs remain in their existing locations.
            // Abort if their media depends on relocated VM data.
            for vm in originalVMs {

                guard let path = vm.path else {
                    continue
                }

                let vmURL = URL(
                    fileURLWithPath: path,
                    isDirectory: true
                ).standardizedFileURL

                if items.contains(where: {
                    $0.source.path == vmURL.path
                }) {
                    continue
                }

                let config = vmURL.appendingPathComponent(
                    "86box.cfg"
                )

                let text = try String(
                    contentsOf: config,
                    encoding: .utf8
                )

                _ = try rewriteMediaReferences(
                    in: text,
                    originalVM: vmURL,
                    relocatedVM: nil
                )
            }

            for item in items {

                let staged = workspace.appendingPathComponent(
                    item.destination.lastPathComponent,
                    isDirectory: true
                )

                let before = try Self.storageSnapshot(item.source)

                try fm.copyItem(at: item.source, to: staged)

                let copied = try Self.storageSnapshot(staged)
                let after = try Self.storageSnapshot(item.source)

                guard before == copied,
                      before == after else {

                    throw fail(
                        "VM copy verification failed: " +
                        item.source.lastPathComponent
                    )
                }

                // Only rewrite the verified destination copy.
                let stagedConfig = staged.appendingPathComponent(
                    "86box.cfg"
                )

                let originalText = try String(
                    contentsOf: stagedConfig,
                    encoding: .utf8
                )

                let updatedText = try rewriteMediaReferences(
                    in: originalText,
                    originalVM: item.source,
                    relocatedVM: item.destination
                )

                if updatedText != originalText {

                    try Data(updatedText.utf8).write(
                        to: stagedConfig,
                        options: .atomic
                    )

                    guard try String(
                        contentsOf: stagedConfig,
                        encoding: .utf8
                    ) == updatedText else {

                        throw fail(
                            "Updated VM media references could not be verified."
                        )
                    }
                }

            }

            guard try Data(contentsOf: originalConfig) ==
                        configData else {
                throw fail("The original configuration changed during relocation.")
            }

            let newConfig = workspace.appendingPathComponent("Config")

            try encoder.encode(updatedVMs).write(
                to: newConfig,
                options: .atomic
            )

            let decoded = try JSONDecoder().decode(
                [VM].self,
                from: Data(contentsOf: newConfig)
            )

            guard try encoder.encode(decoded) ==
                        encoder.encode(updatedVMs) else {
                throw fail("Replacement configuration verification failed.")
            }

            return PreparedRelocation(
                plan: self,
                workspace: workspace
            )

        } catch {

            // Only discard the private workspace created
            // by this preparation attempt.
            try? fm.removeItem(at: workspace)

            throw error
        }
    }

    private struct StorageEntry: Equatable {
        let isDirectory: Bool
        let digest: String
    }

    // Compare file contents without loading entire virtual
    // hard disk images into memory.
    private static func storageSnapshot(
        _ root: URL
    ) throws -> [String: StorageEntry] {

        let fm = FileManager.default

        func fail(_ message: String) -> NSError {
            NSError(
                domain: "MacBox.StorageRelocation",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        guard root.path ==
                root.resolvingSymlinksInPath().path,
              let rootAttributes = try? fm.attributesOfItem(
                atPath: root.path
              ),
              rootAttributes[.type] as? FileAttributeType ==
                .typeDirectory else {
            throw fail("Unsafe VM directory.")
        }

        var enumerationError: Error?

        guard let entries = fm.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw fail("Cannot inspect VM directory.")
        }

        var result: [String: StorageEntry] = [:]

        for case let entry as URL in entries {

            let entry = entry.standardizedFileURL
            let relative = entry.pathComponents
                .dropFirst(root.pathComponents.count)
                .joined(separator: "/")

            let attributes = try fm.attributesOfItem(
                atPath: entry.path
            )

            let type = attributes[.type] as? FileAttributeType

            guard !relative.isEmpty,
                  result[relative] == nil,
                  entry.path ==
                    entry.resolvingSymlinksInPath().path else {
                throw fail("Unsafe entry: \(entry.path)")
            }

            if type == .typeDirectory {

                result[relative] = StorageEntry(
                    isDirectory: true,
                    digest: ""
                )

            } else if type == .typeRegular {

                let handle = try FileHandle(
                    forReadingFrom: entry
                )

                defer {
                    try? handle.close()
                }

                var hasher = SHA256()

                while let data = try handle.read(
                    upToCount: 1024 * 1024
                ), !data.isEmpty {

                    hasher.update(data: data)
                }

                let digest = hasher.finalize()
                    .map { String(format: "%02x", $0) }
                    .joined()

                result[relative] = StorageEntry(
                    isDirectory: false,
                    digest: digest
                )

            } else {

                throw fail(
                    "Unsupported file or symbolic link: \(entry.path)"
                )
            }
        }

        if let error = enumerationError {
            throw error
        }

        return result
    }
}

extension VMStorageRelocationPlan {

    // Rewrite recognised 86Box media references without
    // changing unrelated settings or configuration sections.
    // Rewrite paths for an individual VM directory rename.
    //
    // Unlike a library relocation, the source and destination
    // share the same parent directory.

    // MARK: - VM duplication configuration preparation

    private static func duplicationFailure(
        _ message: String
    ) -> NSError {

        NSError(
            domain: "MacBox.VMDuplication",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: message
            ]
        )
    }

    // Remove inherited emulator identity settings.
    //
    // Keep the remaining configuration intact so that
    // the emulator can initialise the duplicate normally.

    // MARK: - Configuration-only duplication

    static func sanitiseConfigurationOnlyDuplicate(
        in configuration: String
    ) throws -> String {

        // Remove complete hard disk configurations,
        // including geometry, speed and bus assignments.

        let hardDiskKeys = try NSRegularExpression(
            pattern: #"^hdd_[0-9]+_.+$"#
        )

        // Detach removable media without removing
        // the emulated drive or its hardware settings.

        let removableMediaKeys = try NSRegularExpression(

            pattern: #"^(?:fdd|cdrom|zip|mo|rdisk|tape|cartridge)_[0-9]+_(?:fn|file|filename|image|image_path|image_history(?:_[0-9]+)?|host_drive|host_device|writeprot|write_protected|position|folder|folder_path|folder_image|prev_image|previous_image|previous_image_path)$"#
        )

        let cassetteMediaKeys = try NSRegularExpression(

            pattern: #"^cassette_(?:file|fn|filename|image_path|image_history(?:_[0-9]+)?|position|mode|append|writeprot|ui_writeprot)$"#
        )

        func matches(
            _ expression: NSRegularExpression,
            _ value: String
        ) -> Bool {

            expression.firstMatch(

                in: value,

                range: NSRange(
                    location: 0,
                    length: (value as NSString).length
                )

            ) != nil
        }

        // Normalise line endings before processing
        // individual configuration lines.

        let normalised = configuration
            .replacingOccurrences(
                of: "\r\n",
                with: "\n"
            )
            .replacingOccurrences(
                of: "\r",
                with: "\n"
            )

        var section = ""

        var retained: [String] = []

        for line in normalised.components(
            separatedBy: "\n"
        ) {

            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            if trimmed.hasPrefix("["),
            trimmed.hasSuffix("]") {

                section = String(
                    trimmed.dropFirst().dropLast()
                )
                .trimmingCharacters(
                    in: .whitespaces
                )
                .lowercased()

                if section != "hard disks" {

                    retained.append(line)
                }

                continue
            }

            // Do not inherit any settings belonging
            // to the original hard disk definitions.

            if section == "hard disks" {

                continue
            }

            guard !trimmed.isEmpty,

                !trimmed.hasPrefix("#"),

                !trimmed.hasPrefix(";"),

                let equals = trimmed.firstIndex(
                    of: "="
                ) else {

                retained.append(line)

                continue
            }

            let key = String(
                trimmed[..<equals]
            )
            .trimmingCharacters(
                in: .whitespaces
            )
            .lowercased()

            if matches(hardDiskKeys, key) ||

                matches(removableMediaKeys, key) ||

                matches(cassetteMediaKeys, key) ||

                key == "floppy_tape_file" {

                continue
            }

            retained.append(line)
        }

        // Reuse the machine identity handling
        // verified during full VM duplication.

        return resetDuplicateMachineIdentity(

            in: retained.joined(
                separator: "\n"
            )
        )
    }

    // Prepare a hardware-only VM configuration.
    //
    // Only configuration resources such as internal
    // shader files may remain attached.

    static func prepareConfigurationOnlyDuplicate(
        in configuration: String,
        source: URL,
        destination: URL
    ) throws -> String {

        let source = source.standardizedFileURL

        let destination =
            destination.standardizedFileURL

        let sanitised =
            try sanitiseConfigurationOnlyDuplicate(

                in: configuration
            )

        let shaderRoot = source
            .appendingPathComponent(
                "shaders",
                isDirectory: true
            )

        let shaderKeys = try NSRegularExpression(
            pattern: #"^(?:video_gl_shader|shader[0-9]+)$"#
        )

        for line in sanitised.components(
            separatedBy: "\n"
        ) {

            let trimmed = line.trimmingCharacters(
                in: .whitespaces
            )

            guard !trimmed.hasPrefix("#"),

                !trimmed.hasPrefix(";"),

                let equals = trimmed.firstIndex(
                    of: "="
                ) else {

                continue
            }

            let key = String(
                trimmed[..<equals]
            )
            .trimmingCharacters(
                in: .whitespaces
            )
            .lowercased()

            guard shaderKeys.firstMatch(

                in: key,

                range: NSRange(
                    location: 0,
                    length: (key as NSString).length
                )

            ) != nil else {

                continue
            }

            let value = String(

                trimmed[
                    trimmed.index(after: equals)...
                ]

            ).trimmingCharacters(
                in: .whitespaces
            )

            if value.isEmpty {

                continue
            }

            let shader = URL(

                fileURLWithPath:

                    value.hasPrefix("/")
                        ? value
                        : source.path + "/" + value

            ).standardizedFileURL

            // Configuration-only copies must not
            // depend on external shader directories
            // or unrelated files inside the source VM.

            try requireDirectory(shaderRoot)

            guard shader.path.hasPrefix(
                    shaderRoot.path + "/"
                ),

                shader.path ==
                    shader.resolvingSymlinksInPath().path,

                shader.pathExtension.lowercased() ==
                    "glsl" else {

                throw duplicationFailure(

                    "Unsupported shader dependency: \(value)"
                )
            }
        }

        // Reuse the full duplication validator after
        // all supported media references are removed.
        //
        // This rejects missing resources, symbolic
        // links and unfamiliar file dependencies.

        return try prepareDuplicateConfiguration(

            in: sanitised,

            source: source,

            destination: destination
        )
    }

    static func resetDuplicateMachineIdentity(
        in configuration: String
    ) -> String {

        var section = ""

        let lines = configuration.components(
            separatedBy: "\n"
        )

        var retained: [String] = []

        for line in lines {

            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            if trimmed.hasPrefix("["),
            trimmed.hasSuffix("]") {

                section = String(
                    trimmed.dropFirst().dropLast()
                ).trimmingCharacters(
                    in: .whitespaces
                ).lowercased()

                retained.append(line)

                continue
            }

            if !trimmed.hasPrefix("#"),

            !trimmed.hasPrefix(";"),

            let equals = trimmed.firstIndex(of: "=") {

                let key = String(
                    trimmed[..<equals]
                ).trimmingCharacters(
                    in: .whitespaces
                ).lowercased()

                // The copied machine must not inherit
                // the original emulator UUID.

                if section == "general",
                key == "uuid" {

                    continue
                }

                // Network devices store their MAC
                // addresses in device-specific sections.

                if key == "mac" {

                    continue
                }
            }

            retained.append(line)
        }

        return retained.joined(separator: "\n")
    }

    // Validate media formats that may depend on other files.

    private static func validateIndependentDuplicateMedia(
        key: String,
        target: URL
    ) throws {

        let ext = target.pathExtension.lowercased()

        if key.hasPrefix("cdrom_") {

            guard ext == "iso" else {

                throw duplicationFailure(
                    "Only self-contained ISO optical images " +
                    "are supported during duplication: \(target.path)"
                )
            }

            return
        }

        guard key.hasPrefix("hdd_") else {

            return
        }

        let supportedExtensions = [
            "hdd", "ima", "img", "raw",
            "hdi", "hdx", "vhd"
        ]

        guard supportedExtensions.contains(ext) else {

            throw duplicationFailure(
                "Unsupported hard disk image format: \(target.path)"
            )
        }

        let handle = try FileHandle(
            forReadingFrom: target
        )

        defer {
            try? handle.close()
        }

        let size = try handle.seekToEnd()

        try handle.seek(toOffset: 0)

        let header = try handle.read(
            upToCount: 512
        ) ?? Data()

        let cookie = Data("conectix".utf8)

        var footer = Data()

        if size >= 512 {

            try handle.seek(
                toOffset: size - 512
            )

            footer = try handle.read(
                upToCount: 512
            ) ?? Data()
        }

        let headerIsVHD =
            header.starts(with: cookie)

        let footerIsVHD =
            footer.starts(with: cookie)

        // Detect VHD images even if the filename
        // uses a different extension.

        if ext == "vhd" ||
            headerIsVHD ||
            footerIsVHD {

            guard footer.count == 512,

                footerIsVHD else {

                throw duplicationFailure(
                    "Invalid or unsupported VHD footer: \(target.path)"
                )
            }

            func diskType(_ data: Data) -> UInt32 {

                let bytes = Array(data)

                return
                    (UInt32(bytes[60]) << 24) |
                    (UInt32(bytes[61]) << 16) |
                    (UInt32(bytes[62]) << 8) |
                    UInt32(bytes[63])
            }

            let type = diskType(footer)

            // VHD disk types:
            // 2 = Fixed
            // 3 = Dynamic
            // 4 = Differencing

            guard type == 2 || type == 3 else {

                throw duplicationFailure(
                    "Differencing or unsupported VHD images " +
                    "cannot be duplicated safely: \(target.path)"
                )
            }

            if type == 3 {

                guard header.count == 512,

                    headerIsVHD,

                    diskType(header) == type else {

                    throw duplicationFailure(
                        "Inconsistent dynamic VHD metadata: \(target.path)"
                    )
                }
            }

            return
        }

        // Reject the legacy 511-byte VHD footer
        // rather than mistake it for a raw image.

        if size >= 511 {

            try handle.seek(
                toOffset: size - 511
            )

            let legacyFooter = try handle.read(
                upToCount: 511
            ) ?? Data()

            if legacyFooter.starts(with: cookie) {

                throw duplicationFailure(
                    "Legacy VHD footer is unsupported: \(target.path)"
                )
            }
        }
    }

        // Prepare a complete duplicate's configuration.
        //
        // This function is read-only. It does not copy,
        // rename or modify any existing files.

        static func prepareDuplicateConfiguration(
            in configuration: String,
            source: URL,
            destination: URL
        ) throws -> String {

            let fm = FileManager.default

            let source = source.standardizedFileURL

            let destination = destination.standardizedFileURL

            try requireDirectory(source)

            guard source.deletingLastPathComponent().path ==
                    destination.deletingLastPathComponent().path,

                source.path.caseInsensitiveCompare(
                    destination.path
                ) != .orderedSame else {

                throw duplicationFailure(
                    "Invalid VM duplication paths."
                )
            }

            let mediaKeys = try NSRegularExpression(

                pattern: #"^(?:hdd_[0-9]+_fn|fdd_[0-9]+_fn|cdrom_[0-9]+_image_path|(?:fdd|cdrom)_[0-9]+_image_history_[0-9]+|(?:zip|mo)_[0-9]+_(?:fn|image_path|image_history_[0-9]+)|video_gl_shader|shader[0-9]+)$"#,

                options: [.caseInsensitive]
            )

            let assignments = try NSRegularExpression(

                pattern: #"(?m)^[ \t]*([^#;\[=\r\n][^=\r\n]*?)[ \t]*=[ \t]*([^\r\n]*)"#,

                options: []
            )

            let original = configuration as NSString

            let matches = assignments.matches(

                in: configuration,

                range: NSRange(
                    location: 0,
                    length: original.length
                )
            )

            // Validate media references before rewriting
            // any configuration values.

            for match in matches {

                let key = original.substring(

                    with: match.range(at: 1)

                ).trimmingCharacters(
                    in: .whitespaces
                ).lowercased()

                var value = original.substring(

                    with: match.range(at: 2)

                ).trimmingCharacters(
                    in: .whitespaces
                )

                guard !value.isEmpty else {
                    continue
                }

                let recognised =
                    mediaKeys.firstMatch(

                        in: key,

                        range: NSRange(

                            location: 0,

                            length: (key as NSString).length
                        )
                    ) != nil

                if !recognised {

                    // Do not silently retain unfamiliar
                    // file or directory references.

                    let pathLike =

                        value.contains("/") ||

                        value.contains("\\") ||

                        value.hasPrefix("~") ||

                        key.hasSuffix("_path") ||

                        key.hasSuffix("_file") ||

                        key.hasSuffix("_fn") ||

                        key.hasSuffix("_filename") ||

                        key == "filename" ||

                        [
                            "img", "ima", "vhd", "vhdx",
                            "vmdk", "qcow", "qcow2",
                            "raw", "hdi", "iso", "chd",
                            "bin", "cue", "nvr"
                        ].contains(
                            (value as NSString)
                                .pathExtension.lowercased()
                        )

                    if pathLike {

                        throw duplicationFailure(

                            "Unsupported file reference in \(key): \(value)"
                        )
                    }

                    continue
                }

                // Preserve write-protection prefixes during
                // rewriting, but inspect the underlying path.

                if value.hasPrefix("wp://") {

                    value = String(
                        value.dropFirst(5)
                    )
                }

                // These references require additional
                // interpretation that cannot safely be
                // assumed during duplication.

                guard !value.isEmpty,

                    !value.hasPrefix("<exe_path>/"),

                    !value.contains("://"),

                    !value.contains("\\"),

                    !value.hasPrefix("~"),

                    !value.hasPrefix("\""),

                    !value.hasSuffix("\""),

                    value.range(

                        of: #"^[A-Za-z]:"#,

                        options: .regularExpression

                    ) == nil else {

                    throw duplicationFailure(

                        "Unsupported media reference in \(key): \(value)"
                    )
                }

                let absolute = value.hasPrefix("/")

                let target = URL(

                    fileURLWithPath: absolute

                        ? value

                        : source.path + "/" + value

                ).standardizedFileURL

                let resolved =
                    target.resolvingSymlinksInPath()

                guard target.path == resolved.path else {

                    throw duplicationFailure(

                        "Symbolic link or ambiguous media reference in \(key): \(value)"
                    )
                }

                // Never create a duplicate that attaches
                // itself to an unexpected destination file.

                guard !contains(destination, target) else {

                    throw duplicationFailure(

                        "A media reference already points into the proposed duplicate directory."
                    )
                }

                let internalMedia = contains(
                    source,
                    target
                )

                if !internalMedia {

                    // Only allow established read-only
                    // external CD-ROM ISO references.
                    //
                    // External hard disks, floppies,
                    // removable disks and unfamiliar
                    // media formats are not shared.

                    let readOnlyISO =

                        key.range(

                            of: #"^cdrom_[0-9]+_(?:image_path|image_history_[0-9]+)$"#,

                            options: .regularExpression

                        ) != nil

                        && target.pathExtension.lowercased()
                            == "iso"

                    guard readOnlyISO else {

                        throw duplicationFailure(

                            "External media cannot safely be shared by the duplicate: \(key) = \(value)"
                        )
                    }
                }

                // Do not duplicate references to missing
                // media, devices or special files.

                guard let attributes =
                    try? fm.attributesOfItem(
                        atPath: target.path
                    ),

                attributes[.type] as? FileAttributeType ==
                    .typeRegular else {

                throw duplicationFailure(

                    "Missing or unsupported media file: \(target.path)"
                )
            }

            try validateIndependentDuplicateMedia(

                key: key,

                target: target
            )
        }

        // Reuse the path rewriting implementation
        // already accepted during Priority 4.3.

        let rewritten =
            try rewriteFolderRenameReferences(

                in: configuration,

                originalVM: source,

                source: source,

                destination: destination
            )

        return resetDuplicateMachineIdentity(
            in: rewritten
        )
    }

    static func rewriteFolderRenameReferences(
        in configuration: String,
        originalVM: URL,
        source: URL,
        destination: URL
    ) throws -> String {
        func fail(_ message: String) -> NSError {

            NSError(
                domain: "MacBox.VMFolderRename",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: message
                ]
            )
        }

        let originalVM = originalVM.standardizedFileURL

        let source = source.standardizedFileURL

        let destination = destination.standardizedFileURL

        guard source.deletingLastPathComponent().path ==
                destination.deletingLastPathComponent().path,

            source.path != destination.path else {

            throw fail(
                "Invalid VM folder rename paths."
            )
        }

        let renamingVM = originalVM.path == source.path

        // Recognise the media fields supported by the
        // existing relocation code, together with shaders.

        let supportedKeys = try NSRegularExpression(

            pattern: #"^(?:hdd_[0-9]+_fn|fdd_[0-9]+_fn|cdrom_[0-9]+_image_path|(?:fdd|cdrom)_[0-9]+_image_history_[0-9]+|(?:zip|mo)_[0-9]+_(?:fn|image_path|image_history_[0-9]+)|video_gl_shader|shader[0-9]+)$"#,

            options: [.caseInsensitive]
        )

        // Inspect all configuration assignments so that
        // unrecognised path-bearing settings can also be
        // checked for unsafe dependencies.

        let assignments = try NSRegularExpression(

            pattern: #"(?m)^[ \t]*([^#;\[=\r\n][^=\r\n]*?)[ \t]*=[ \t]*([^\r\n]*)"#,

            options: []
        )

        let original = configuration as NSString

        let result = NSMutableString(
            string: configuration
        )

        let matches = assignments.matches(

            in: configuration,

            range: NSRange(
                location: 0,
                length: original.length
            )
        )

        for match in matches.reversed() {

            let key = original.substring(
                with: match.range(at: 1)
            ).trimmingCharacters(
                in: .whitespaces
            )

            let range = match.range(at: 2)

            let existingValue = original.substring(
                with: range
            )

            let trimmedValue = existingValue
                .trimmingCharacters(
                    in: .whitespaces
                )

            guard !trimmedValue.isEmpty else {
                continue
            }

            let recognised =
                supportedKeys.firstMatch(

                    in: key,

                    range: NSRange(
                        location: 0,
                        length: (key as NSString).length
                    )
                ) != nil

            // Ordinary non-path settings must remain
            // completely untouched.

            guard recognised ||
                    trimmedValue.contains("/") ||
                    trimmedValue.contains("\\") ||
                    trimmedValue.hasPrefix("~") else {

                continue
            }

            var value = trimmedValue

            var prefix = ""

            if value.hasPrefix("wp://") {

                prefix = "wp://"

                value = String(value.dropFirst(5))
            }

            if value.hasPrefix("<exe_path>/") ||
                value.hasPrefix("ioctl://") {

                continue
            }

            let unsupported =

                value.isEmpty ||

                value.contains("://") ||

                value.contains("\\") ||

                value.hasPrefix("~") ||

                value.hasPrefix("\"") ||

                value.hasSuffix("\"") ||

                value.range(
                    of: #"^[A-Za-z]:"#,
                    options: .regularExpression
                ) != nil

            if unsupported {

                if recognised ||
                    value.contains(source.path) ||
                    value.contains(destination.path) ||
                    (
                        value.contains("..") &&
                        value.contains(source.lastPathComponent)
                    ) {

                    throw fail(
                        "Unsupported path reference in \(key): \(value)"
                    )
                }

                continue
            }

            let isAbsolute = value.hasPrefix("/")

            let originalTarget = URL(

                fileURLWithPath: isAbsolute
                    ? value
                    : originalVM.path + "/" + value

            ).standardizedFileURL

            let resolvedTarget =
                originalTarget.resolvingSymlinksInPath()

            let referencesSource = Self.contains(
                source,
                originalTarget
            )

            let resolvesIntoSource = Self.contains(
                source,
                resolvedTarget
            )

            let referencesDestination = Self.contains(
                destination,
                originalTarget
            )

            let resolvesIntoDestination = Self.contains(
                destination,
                resolvedTarget
            )

            // A previously external reference must not
            // accidentally attach itself to the newly
            // renamed VM directory.

            guard !referencesDestination,

                !resolvesIntoDestination else {

                throw fail(
                    "An existing configuration references the proposed destination: \(key)"
                )
            }

            // Do not rewrite paths reaching the source
            // through a symbolic link or ambiguous spelling.

            if resolvesIntoSource && !referencesSource {

                throw fail(
                    "A configuration references the VM through a symbolic link: \(key)"
                )
            }

            // Another VM must not lose access to media
            // belonging to the directory being renamed.

            if !renamingVM {

                if referencesSource ||
                    resolvesIntoSource {

                    throw fail(
                        "Another virtual machine references the folder being renamed: \(key)"
                    )
                }

                continue
            }

            let replacement: String

            if referencesSource {

                let sourceComponents =
                    source.pathComponents

                let targetComponents =
                    originalTarget.pathComponents

                guard targetComponents.count >=
                        sourceComponents.count,

                    Array(
                        targetComponents.prefix(
                            sourceComponents.count
                        )
                    ) == sourceComponents,

                    originalTarget.path ==
                        resolvedTarget.path else {

                    throw fail(
                        "Ambiguous internal path: \(value)"
                    )
                }

                let suffix = targetComponents

                    .dropFirst(
                        sourceComponents.count
                    )

                    .joined(separator: "/")

                let newTarget: URL

                if suffix.isEmpty {

                    newTarget = destination

                } else {

                    newTarget = destination
                        .appendingPathComponent(
                            suffix
                        )
                }

                if isAbsolute {

                    // Unknown absolute path settings must
                    // not be silently rewritten.

                    guard recognised else {

                        throw fail(
                            "Unsupported internal absolute path setting: \(key)"
                        )
                    }

                    replacement = newTarget.path

                } else {

                    let projectedTarget = URL(

                        fileURLWithPath:
                            destination.path + "/" + value

                    ).standardizedFileURL

                    if projectedTarget.path ==
                        newTarget.path {

                        // The relative reference remains
                        // valid without modification.

                        continue
                    }

                    guard recognised else {

                        throw fail(
                            "Unsupported internal relative path setting: \(key)"
                        )
                    }

                    replacement =
                        suffix.isEmpty ? "." : suffix
                }

            } else if isAbsolute {

                // External absolute references are
                // independent of the folder name.

                continue

            } else {

                let projectedTarget = URL(

                    fileURLWithPath:
                        destination.path + "/" + value

                ).standardizedFileURL

                if projectedTarget.path ==
                    originalTarget.path {

                    // Same-parent rename preserves this
                    // external relative reference.

                    continue
                }

                guard recognised else {

                    throw fail(
                        "Unsupported external relative path setting: \(key)"
                    )
                }

                // Retain the original media destination
                // if its relative spelling cannot survive
                // the directory rename.

                replacement = originalTarget.path
            }

            let finalValue = prefix + replacement

            guard finalValue.utf8.count <= 500 else {

                throw fail(
                    "Renamed media path is too long for safe use: \(key)"
                )
            }

            // Preserve surrounding whitespace and avoid
            // modifying unrelated settings or sections.

            guard let valueRange = existingValue.range(
                of: trimmedValue,
                options: .literal
            ) else {

                throw fail(
                    "Cannot identify the configuration value: \(key)"
                )
            }

            let updatedValue =
                existingValue.replacingCharacters(
                    in: valueRange,
                    with: finalValue
                )

            if updatedValue != existingValue {

                result.replaceCharacters(
                    in: range,
                    with: updatedValue
                )
            }
        }

        return result as String
    }

    func rewriteMediaReferences(
        in configuration: String,
        originalVM: URL,
        relocatedVM: URL?
    ) throws -> String {

        func fail(_ message: String) -> NSError {
            NSError(
                domain: "MacBox.StorageRelocation",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        let originalVM = originalVM.standardizedFileURL

        let expression = try NSRegularExpression(
            pattern: #"(?m)^[ \t]*(?:hdd_[0-9]+_fn|fdd_[0-9]+_fn|cdrom_[0-9]+_image_path|(?:fdd|cdrom)_[0-9]+_image_history_[0-9]+)[ \t]*=[ \t]*([^\r\n]*)"#,
            options: [.caseInsensitive]
        )

        let original = configuration as NSString
        let result = NSMutableString(string: configuration)

        let matches = expression.matches(
            in: configuration,
            range: NSRange(
                location: 0,
                length: original.length
            )
        )

        // Process backwards so earlier character ranges
        // remain valid after replacements.
        for match in matches.reversed() {

            let range = match.range(at: 1)

            let existingValue = original.substring(
                with: range
            )

            var value = existingValue.trimmingCharacters(
                in: .whitespaces
            )

            guard !value.isEmpty else {
                continue
            }

            // Preserve the 86Box write-protection prefix.
            var prefix = ""

            if value.hasPrefix("wp://") {
                prefix = "wp://"
                value = String(value.dropFirst(5))
            }

            // These references are independent of the VM's
            // storage location.
            if value.hasPrefix("<exe_path>/") ||
                value.hasPrefix("ioctl://") {
                continue
            }

            guard !value.isEmpty,
                  !value.contains("://"),
                  !value.contains("\\"),
                  !value.hasPrefix("~"),
                  !value.hasPrefix("\""),
                  !value.hasSuffix("\""),
                  value.range(
                    of: #"^[A-Za-z]:"#,
                    options: .regularExpression
                  ) == nil else {

                throw fail(
                    "Unsupported media reference: \(value)"
                )
            }

            let isAbsolute = value.hasPrefix("/")

            let originalTarget = URL(
                fileURLWithPath: isAbsolute
                    ? value
                    : originalVM.path + "/" + value
            ).standardizedFileURL

            // Check whether this media belongs to any VM
            // participating in the relocation.
            let matchingItem = items.first {
                Self.contains($0.source, originalTarget)
            }

            let resolvedTarget =
                originalTarget.resolvingSymlinksInPath()

            if matchingItem == nil &&
                items.contains(where: {
                    Self.contains($0.source, resolvedTarget)
                }) {

                throw fail(
                    "Media references relocated storage through a symbolic link."
                )
            }

            // An external VM must not silently lose access
            // to media inside a relocated VM directory.
            if relocatedVM == nil {

                if matchingItem != nil {
                    throw fail(
                        "An external VM references media inside a VM being relocated."
                    )
                }

                continue
            }

            let replacement: String

            if let item = matchingItem {

                let sourceComponents =
                    item.source.pathComponents

                let targetComponents =
                    originalTarget.pathComponents

                guard targetComponents.count >
                        sourceComponents.count,
                      Array(
                        targetComponents.prefix(
                            sourceComponents.count
                        )
                      ) == sourceComponents,
                      originalTarget.path ==
                        resolvedTarget.path else {

                    throw fail(
                        "Ambiguous managed media reference: \(value)"
                    )
                }

                let suffix = targetComponents
                    .dropFirst(sourceComponents.count)
                    .joined(separator: "/")

                if !isAbsolute &&
                    item.source.path == originalVM.path {

                    // Media inside its own VM remains relative.
                    replacement = suffix

                } else {

                    // Absolute internal paths and references
                    // between relocated VMs follow their data.
                    replacement = item.destination
                        .appendingPathComponent(suffix)
                        .path
                }

            } else if isAbsolute {

                // External absolute paths remain unchanged.
                continue

            } else {

                // Relative external paths must continue
                // pointing to their original location.
                replacement = originalTarget.path
            }

            let finalValue = prefix + replacement

            guard finalValue.utf8.count <= 500 else {
                throw fail(
                    "Relocated media path is too long for safe use."
                )
            }

            if finalValue != existingValue {
                result.replaceCharacters(
                    in: range,
                    with: finalValue
                )
            }
        }

        return result as String
    }
}

extension VMStorageRelocationPlan {

    private struct PublicationIdentity: Codable, Equatable {
        let device: Int64
        let inode: UInt64
    }

    private struct PublicationEntry: Codable, Equatable {
        let name: String
        let identity: PublicationIdentity
    }

    private struct RetirementRecord: Codable, Equatable {
        let source: String
        let configIdentity: PublicationIdentity
        let configDigest: String
        let directories: [PublicationEntry]
    }

    private struct PublicationJournal: Codable {
        let source: String
        let destination: String
        let entries: [PublicationEntry]
        let retirement: RetirementRecord
    }

    private static func publicationFailure(
        _ message: String
    ) -> NSError {

        NSError(
            domain: "MacBox.StorageRelocation",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private static func publicationIdentity(
        _ url: URL
    ) throws -> PublicationIdentity {

        var information = stat()

        guard url.path.withCString({
            Darwin.lstat($0, &information)
        }) == 0 else {

            throw publicationFailure(
                "Cannot identify relocation item: \(url.path)"
            )
        }

        return PublicationIdentity(
            device: Int64(information.st_dev),
            inode: UInt64(information.st_ino)
        )
    }

    // Publish an item without ever overwriting an
    // existing destination file or directory.
    private static func exclusiveRename(
        from source: URL,
        to destination: URL
    ) throws {

        let result = source.path.withCString { oldPath in
            destination.path.withCString { newPath in

                renamex_np(
                    oldPath,
                    newPath,
                    UInt32(RENAME_EXCL)
                )
            }
        }

        if result != 0 {

            let errorCode = errno

            throw publicationFailure(
                "Cannot relocate \(source.lastPathComponent): " +
                String(cString: strerror(errorCode))
            )
        }
    }

    // Publish the prepared library. The original library
    // remains untouched until a later transaction stage.
    //
    // The optional callback is used by our acceptance tests
    // to simulate a failure during publication.
    static func publish(
        _ prepared: PreparedRelocation,
        beforeMove: ((Int) throws -> Void)? = nil
    ) throws {

        let plan = prepared.plan
        let workspace = prepared.workspace

        try requireDirectory(plan.source)
        try requireDirectory(plan.destination)
        try requireDirectory(workspace)

        guard workspace.deletingLastPathComponent().path ==
                plan.destination.path,
              workspace.lastPathComponent.hasPrefix(
                ".MacBox-Relocation-"
              ) else {

            throw publicationFailure(
                "Invalid relocation workspace."
            )
        }

        let originalConfig = plan.source
            .appendingPathComponent("Config")

        let originalData = try Data(
            contentsOf: originalConfig
        )

        let originalVMs = try JSONDecoder().decode(
            [VM].self,
            from: originalData
        )

        // Recheck destination conflicts and configuration
        // changes before publishing anything.
        let freshPlan = try make(
            source: plan.source,
            destination: plan.destination,
            vms: originalVMs
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let expectedConfig = try encoder.encode(
            plan.updatedVMs
        )

        guard try encoder.encode(freshPlan.updatedVMs) ==
                    expectedConfig,
              freshPlan.items.map({ $0.source.path }) ==
                    plan.items.map({ $0.source.path }) else {

            throw publicationFailure(
                "The original VM configuration has changed."
            )
        }

        // Revalidate the prepared VM data and rewritten
        // configurations before making them visible.
        for item in plan.items {

            let staged = workspace.appendingPathComponent(
                item.destination.lastPathComponent
            )

            var originalSnapshot = try storageSnapshot(
                item.source
            )

            var stagedSnapshot = try storageSnapshot(
                staged
            )

            originalSnapshot.removeValue(
                forKey: "86box.cfg"
            )

            stagedSnapshot.removeValue(
                forKey: "86box.cfg"
            )

            guard originalSnapshot == stagedSnapshot else {

                throw publicationFailure(
                    "VM data changed during preparation: " +
                    item.source.lastPathComponent
                )
            }

            let originalText = try String(
                contentsOf: item.source.appendingPathComponent(
                    "86box.cfg"
                ),
                encoding: .utf8
            )

            let expectedText = try plan.rewriteMediaReferences(
                in: originalText,
                originalVM: item.source,
                relocatedVM: item.destination
            )

            let stagedText = try String(
                contentsOf: staged.appendingPathComponent(
                    "86box.cfg"
                ),
                encoding: .utf8
            )

            guard expectedText == stagedText else {

                throw publicationFailure(
                    "Prepared VM configuration has changed."
                )
            }
        }

        let stagedConfig = workspace
            .appendingPathComponent("Config")

        let decodedConfig = try JSONDecoder().decode(
            [VM].self,
            from: Data(contentsOf: stagedConfig)
        )

        guard try encoder.encode(decodedConfig) ==
                    expectedConfig else {

            throw publicationFailure(
                "Prepared library configuration is invalid."
            )
        }

        guard try Data(contentsOf: originalConfig) ==
                    originalData else {

            throw publicationFailure(
                "Original configuration changed during verification."
            )
        }

        // Config is always published last.
        let names = plan.items.map {
            $0.destination.lastPathComponent
        } + ["Config"]

        let entries = try names.map { name in

            PublicationEntry(
                name: name,
                identity: try publicationIdentity(
                    workspace.appendingPathComponent(name)
                )
            )
        }

        // Record the intended transaction before publishing
        // any item. Retain this information for recovery.
        let journalURL = workspace.appendingPathComponent(
            ".MacBox-Publication.json"
        )

        let retirement = RetirementRecord(
            source: plan.source.path,
            configIdentity: try publicationIdentity(originalConfig),
            configDigest: sha256(originalData),
            directories: try plan.items.map { item in
                PublicationEntry(
                    name: item.source.lastPathComponent,
                    identity: try publicationIdentity(item.source)
                )
            }
        )

        let journal = PublicationJournal(
            source: plan.source.path,
            destination: plan.destination.path,
            entries: entries,
            retirement: retirement
        )

        try encoder.encode(journal).write(
            to: journalURL,
            options: .withoutOverwriting
        )

        var published: [PublicationEntry] = []

        do {

            for (index, entry) in entries.enumerated() {

                try beforeMove?(index)

                let staged = workspace.appendingPathComponent(
                    entry.name
                )

                let final = plan.destination
                    .appendingPathComponent(entry.name)

                guard try publicationIdentity(staged) ==
                            entry.identity else {

                    throw publicationFailure(
                        "Prepared relocation item has changed."
                    )
                }

                try exclusiveRename(
                    from: staged,
                    to: final
                )

                published.append(entry)
            }

        } catch {

            let publicationError = error

            // Reverse only moves performed by this
            // transaction. Never delete destination data.
            do {

                for entry in published.reversed() {

                    let final = plan.destination
                        .appendingPathComponent(entry.name)

                    let staged = workspace
                        .appendingPathComponent(entry.name)

                    guard try publicationIdentity(final) ==
                                entry.identity else {

                        throw publicationFailure(
                            "Published item changed during rollback."
                        )
                    }

                    try exclusiveRename(
                        from: final,
                        to: staged
                    )
                }

            } catch {

                throw publicationFailure(
                    "Relocation publication and rollback failed. " +
                    "The original library has been retained. " +
                    "Recovery workspace: \(workspace.path). " +
                    error.localizedDescription
                )
            }

            throw publicationError
        }
    }
}

extension VMStorageRelocationPlan {

    private struct PendingActivation: Codable {
        let source: String
        let destination: String
        let workspace: String
    }

    // Unlike fileExists(), this also detects dangling
    // symbolic links and propagates unexpected errors.
    private static func identityIfPresent(
        _ url: URL
    ) throws -> PublicationIdentity? {

        var information = stat()

        let result = url.path.withCString {
            Darwin.lstat($0, &information)
        }

        if result != 0 {

            if errno == ENOENT {
                return nil
            }

            throw publicationFailure(
                "Cannot inspect relocation path: \(url.path)"
            )
        }

        return PublicationIdentity(
            device: Int64(information.st_dev),
            inode: UInt64(information.st_ino)
        )
    }

    // Record a pending storage change before publishing
    // any destination files.
    static func beginActivation(
        _ prepared: PreparedRelocation,
        recordURL: URL
    ) throws {

        let fm = FileManager.default
        let plan = prepared.plan
        let workspace = prepared.workspace

        try requireDirectory(plan.source)
        try requireDirectory(plan.destination)
        try requireDirectory(workspace)
        try requireDirectory(
            recordURL.deletingLastPathComponent()
        )

        guard workspace.deletingLastPathComponent().path ==
                plan.destination.path,
              workspace.lastPathComponent.hasPrefix(
                ".MacBox-Relocation-"
              ),
              try identityIfPresent(recordURL) == nil,
              try identityIfPresent(
                workspace.appendingPathComponent(
                    ".MacBox-Publication.json"
                )
              ) == nil else {

            throw publicationFailure(
                "An existing relocation requires recovery."
            )
        }

        let pending = PendingActivation(
            source: plan.source.path,
            destination: plan.destination.path,
            workspace: workspace.path
        )

        let temporary = recordURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                ".MacBox-Pending-\(UUID().uuidString)"
            )

        defer {
            try? fm.removeItem(at: temporary)
        }

        try JSONEncoder().encode(pending).write(
            to: temporary,
            options: .withoutOverwriting
        )

        try fm.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: temporary.path
        )

        try exclusiveRename(
            from: temporary,
            to: recordURL
        )
    }

    // Recover according to the currently selected
    // storage location.
    //
    // Returns true if a pending activation was handled.
    @discardableResult
    static func recoverPendingActivation(
        recordURL: URL,
        activeStorage: URL
    ) throws -> Bool {

        let fm = FileManager.default

        guard try identityIfPresent(recordURL) != nil else {
            return false
        }

        guard recordURL.path ==
                recordURL.resolvingSymlinksInPath().path,
              let attributes = try? fm.attributesOfItem(
                atPath: recordURL.path
              ),
              attributes[.type] as? FileAttributeType ==
                .typeRegular else {

            throw publicationFailure(
                "Unsafe pending relocation record."
            )
        }

        let pending = try JSONDecoder().decode(
            PendingActivation.self,
            from: Data(contentsOf: recordURL)
        )

        let source = URL(
            fileURLWithPath: pending.source,
            isDirectory: true
        ).standardizedFileURL

        let destination = URL(
            fileURLWithPath: pending.destination,
            isDirectory: true
        ).standardizedFileURL

        let workspace = URL(
            fileURLWithPath: pending.workspace,
            isDirectory: true
        ).standardizedFileURL

        let active = activeStorage.standardizedFileURL

        try requireDirectory(source)
        try requireDirectory(destination)
        try requireDirectory(workspace)

        guard !contains(source, destination),
              !contains(destination, source),
              workspace.deletingLastPathComponent().path ==
                destination.path,
              workspace.lastPathComponent.hasPrefix(
                ".MacBox-Relocation-"
              ),
              active.path == source.path ||
                active.path == destination.path else {

            throw publicationFailure(
                "The pending relocation paths are inconsistent."
            )
        }

        let journalURL = workspace.appendingPathComponent(
            ".MacBox-Publication.json"
        )

        // If publication never began, nothing was moved.
        if try identityIfPresent(journalURL) == nil {

            guard active.path == source.path else {
                throw publicationFailure(
                    "Active relocation has no publication journal."
                )
            }

            try fm.removeItem(at: recordURL)

            return true
        }

        guard journalURL.path ==
                journalURL.resolvingSymlinksInPath().path,
              let journalAttributes = try? fm.attributesOfItem(
                atPath: journalURL.path
              ),
              journalAttributes[.type] as? FileAttributeType ==
                .typeRegular else {

            throw publicationFailure(
                "Unsafe relocation journal."
            )
        }

        let journal = try JSONDecoder().decode(
            PublicationJournal.self,
            from: Data(contentsOf: journalURL)
        )

        let names = journal.entries.map { $0.name }

        guard journal.source == source.path,
              journal.destination == destination.path,
              names.last == "Config",
              Set(names.map { $0.lowercased() }).count ==
                names.count,
              names.allSatisfy({
                !$0.isEmpty &&
                $0 != "." &&
                $0 != ".." &&
                !$0.contains("/") &&
                !$0.contains("\0")
              }) else {

            throw publicationFailure(
                "Invalid relocation publication journal."
            )
        }

        // If the destination is already active, the
        // storage switch must not be reversed.
        if active.path == destination.path {

            for entry in journal.entries {

                let final = destination
                    .appendingPathComponent(entry.name)

                let staged = workspace
                    .appendingPathComponent(entry.name)

                guard try identityIfPresent(final) ==
                            entry.identity,
                      try identityIfPresent(staged) == nil else {

                    throw publicationFailure(
                        "Activated relocation is incomplete: " +
                        entry.name
                    )
                }
            }

            try retireOriginalLibrary(
                journal.retirement,
                workspace: workspace,
                source: source
            )

            try fm.removeItem(at: recordURL)

            return true
        }

        // The original library is still active.
        // Identify exactly which publication moves
        // require reversal before changing anything.
        var restore: [PublicationEntry] = []

        for entry in journal.entries.reversed() {

            let final = destination
                .appendingPathComponent(entry.name)

            let staged = workspace
                .appendingPathComponent(entry.name)

            let stagedIdentity =
                try identityIfPresent(staged)

            let finalIdentity =
                try identityIfPresent(final)

            if stagedIdentity == entry.identity {

                // This item was never published or has
                // already been rolled back.
                guard finalIdentity != entry.identity else {

                    throw publicationFailure(
                        "Ambiguous recovery item: " +
                        entry.name
                    )
                }

                continue
            }

            guard stagedIdentity == nil,
                  finalIdentity == entry.identity else {

                throw publicationFailure(
                    "Cannot safely recover: " +
                    entry.name
                )
            }

            restore.append(entry)
        }

        // Reverse only this transaction's own moves.
        for entry in restore {

            let final = destination
                .appendingPathComponent(entry.name)

            let staged = workspace
                .appendingPathComponent(entry.name)

            guard try identityIfPresent(final) ==
                        entry.identity else {

                throw publicationFailure(
                    "Recovery item changed: " +
                    entry.name
                )
            }

            try exclusiveRename(
                from: final,
                to: staged
            )
        }

        try fm.removeItem(at: recordURL)

        return true
    }
}

// MARK: - Custom VM templates

extension VMStorageRelocationPlan {

    struct CustomVMTemplate: Codable {

        let format: Int
        let id: UUID
        let name: String
        let description: String
        let machineLogo: String?
    }

    private static func templateFailure(
        _ message: String
    ) -> NSError {

        NSError(
            domain: "MacBox.CustomVMTemplate",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: message
            ]
        )
    }

    // Keep custom templates outside the application
    // bundle and isolate each build environment.

    static func customVMTemplateRoot() throws -> URL {

        let fm = FileManager.default

        let support = try fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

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

        let root = support

            .appendingPathComponent(
                identifier,
                isDirectory: true
            )

            .appendingPathComponent(
                "CustomVMTemplates",
                isDirectory: true
            )

            .standardizedFileURL

        guard root.path ==
                root.resolvingSymlinksInPath().path else {

            throw templateFailure(
                "The custom template storage path is unsafe."
            )
        }

        try fm.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [
                .posixPermissions: 0o700
            ]
        )

        try requireDirectory(root)

        return root
    }

    static func customVMTemplateDirectory(
        root: URL,
        id: UUID
    ) -> URL {

        root.appendingPathComponent(

            "Template-" + id.uuidString,

            isDirectory: true
        )
    }

    private static func validateCustomTemplateMetadata(
        _ template: CustomVMTemplate
    ) throws {

        guard template.format == 1 else {

            throw templateFailure(
                "Unsupported custom template format."
            )
        }

        guard !template.name.isEmpty,

              template.name.count <= 32,

              template.name ==
                template.name.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),

              !template.name.unicodeScalars.contains(
                where: {
                    CharacterSet.controlCharacters.contains($0)
                }
              ) else {

            throw templateFailure(
                "Enter a valid template name of up to 32 characters."
            )
        }

        guard template.description.count <= 2048 else {

            throw templateFailure(
                "Template descriptions must not exceed 2048 characters."
            )
        }
    }

    // Convert a VM configuration into a portable
    // hardware-only template configuration.

    static func portableCustomTemplateConfiguration(
        in configuration: String,
        source: URL
    ) throws -> String {

        let source = source.standardizedFileURL

        // Our existing duplication validator expects
        // a sibling destination. This is a hypothetical
        // path used for validation only.

        let hypotheticalDestination = source

            .deletingLastPathComponent()

            .appendingPathComponent(

                "Template-Preparation-" + UUID().uuidString,

                isDirectory: true
            )

        let prepared =
            try prepareConfigurationOnlyDuplicate(

                in: configuration,

                source: source,

                destination: hypotheticalDestination
            )

        let shaderRoot = hypotheticalDestination

            .appendingPathComponent(
                "shaders",
                isDirectory: true
            )

        let shaderKeys = try NSRegularExpression(
            pattern: #"^(?:video_gl_shader|shader[0-9]+)$"#
        )

        var portableLines: [String] = []

        for line in prepared.components(
            separatedBy: "\n"
        ) {

            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            guard !trimmed.hasPrefix("#"),

                  !trimmed.hasPrefix(";"),

                  let equals = trimmed.firstIndex(
                    of: "="
                  ) else {

                portableLines.append(line)

                continue
            }

            let key = String(
                trimmed[..<equals]
            )
            .trimmingCharacters(
                in: .whitespaces
            )
            .lowercased()

            guard shaderKeys.firstMatch(

                in: key,

                range: NSRange(
                    location: 0,
                    length: (key as NSString).length
                )

            ) != nil else {

                portableLines.append(line)

                continue
            }

            let value = String(

                trimmed[
                    trimmed.index(after: equals)...
                ]

            ).trimmingCharacters(
                in: .whitespaces
            )

            guard !value.isEmpty else {

                portableLines.append(line)

                continue
            }

            let resource = URL(

                fileURLWithPath:

                    value.hasPrefix("/")
                        ? value
                        : hypotheticalDestination.path +
                            "/" + value

            ).standardizedFileURL

            guard resource.path.hasPrefix(
                      shaderRoot.path + "/"
                  ),

                  resource.pathExtension.lowercased()
                    == "glsl" else {

                throw templateFailure(
                    "Invalid portable shader reference: \(value)"
                )
            }

            let relativePath = String(

                resource.path.dropFirst(
                    hypotheticalDestination.path.count + 1
                )
            )

            portableLines.append(
                "\(key) = \(relativePath)"
            )
        }

        return portableLines.joined(
            separator: "\n"
        )
    }

    // Read and validate an individual published
    // custom template.

    static func loadCustomVMTemplate(
        root: URL,
        id: UUID
    ) throws -> CustomVMTemplate {

        let root = root.standardizedFileURL

        try requireDirectory(root)

        let directory =
            customVMTemplateDirectory(
                root: root,
                id: id
            )

        try requireDirectory(directory)

        try inspectFolderRenameTree(directory)

        let metadataURL = directory
            .appendingPathComponent("Template.json")

        let template = try JSONDecoder().decode(

            CustomVMTemplate.self,

            from: readFolderRenameFile(metadataURL)
        )

        try validateCustomTemplateMetadata(template)

        guard template.id == id else {

            throw templateFailure(
                "Custom template identity does not match its directory."
            )
        }

        let configurationURL = directory
            .appendingPathComponent("86box.cfg")

        let configurationData =
            try readFolderRenameFile(configurationURL)

        guard let configuration = String(

            data: configurationData,

            encoding: .utf8

        ) else {

            throw templateFailure(
                "Custom template configuration is not valid UTF-8."
            )
        }

        // Revalidate the saved configuration and
        // all referenced resources. A valid published
        // template must already be portable.

        let validated =
            try portableCustomTemplateConfiguration(

                in: configuration,

                source: directory
            )

        guard validated == configuration else {

            throw templateFailure(
                "The custom template contains inherited or non-portable configuration settings."
            )
        }

        return template
    }

    // Discover published custom templates.
    //
    // Private staging directories are deliberately
    // excluded from discovery.

    // Remove a published custom template without
    // modifying any virtual machine or built-in template.

    static func deleteCustomVMTemplate(
        root: URL,
        id: UUID
    ) throws {

        let fm = FileManager.default

        let root = root.standardizedFileURL

        try requireDirectory(root)

        let directory = customVMTemplateDirectory(
            root: root,
            id: id
        )

        try requireDirectory(directory)

        guard directory.deletingLastPathComponent().path ==
                root.path else {

            throw templateFailure(
                "Invalid custom template deletion path."
            )
        }

        let identity =
            try publicationIdentity(directory)

        let template = try loadCustomVMTemplate(
            root: root,
            id: id
        )

        guard try publicationIdentity(directory) ==
                identity else {

            throw templateFailure(
                "The custom template changed before deletion."
            )
        }

        // Use the macOS Trash rather than permanently
        // deleting the template's files.

        try fm.trashItem(
            at: directory,
            resultingItemURL: nil
        )

        guard try identityIfPresent(directory) == nil else {

            throw templateFailure(
                "The custom template could not be removed."
            )
        }

        NSLog(
            "MacBox: Moved custom VM template %@ to Trash.",
            template.name
        )
    }

    static func listCustomVMTemplates(
        root: URL
    ) throws -> [CustomVMTemplate] {

        let fm = FileManager.default

        let root = root.standardizedFileURL

        try requireDirectory(root)

        let entries = try fm.contentsOfDirectory(

            at: root,

            includingPropertiesForKeys: nil
        )

        let prefix = "Template-"

        var templates: [CustomVMTemplate] = []

        for entry in entries {

            let filename = entry.lastPathComponent

            guard filename.hasPrefix(prefix) else {

                continue
            }

            guard let id = UUID(

                uuidString: String(
                    filename.dropFirst(prefix.count)
                )

            ),

            filename == prefix + id.uuidString else {

                throw templateFailure(
                    "Invalid published template directory: \(filename)"
                )
            }

            let template =
                try loadCustomVMTemplate(

                    root: root,

                    id: id
                )

            templates.append(template)
        }

        return templates.sorted {

            $0.name.localizedCaseInsensitiveCompare(
                $1.name
            ) == .orderedAscending
        }
    }

    // Create a verified, independent custom template
    // without modifying the original VM.

    @discardableResult
    static func saveCustomVMTemplate(
        source: URL,
        root: URL,
        name: String,
        description: String,
        machineLogo: String? = nil
    ) throws -> CustomVMTemplate {

        let fm = FileManager.default

        let source = source.standardizedFileURL

        let root = root.standardizedFileURL

        try requireDirectory(source)

        try requireDirectory(root)

        guard !contains(source, root),

              !contains(root, source) else {

            throw templateFailure(
                "The custom template library must be independent of the source VM."
            )
        }

        let template = CustomVMTemplate(

            format: 1,

            id: UUID(),

            name: name,

            description: description,

            machineLogo: machineLogo
        )

        try validateCustomTemplateMetadata(template)

        let existing =
            try listCustomVMTemplates(
                root: root
            )

        guard !existing.contains(where: {

            $0.name.precomposedStringWithCanonicalMapping

                .caseInsensitiveCompare(

                    name.precomposedStringWithCanonicalMapping

                ) == .orderedSame

        }) else {

            throw templateFailure(
                "A custom template with this name already exists."
            )
        }

        try inspectFolderRenameTree(source)

        let sourceIdentity =
            try publicationIdentity(source)

        let sourceConfig = source
            .appendingPathComponent("86box.cfg")

        let originalConfiguration =
            try readFolderRenameFile(sourceConfig)

        guard let configuration = String(

            data: originalConfiguration,

            encoding: .utf8

        ) else {

            throw templateFailure(
                "The source VM configuration is not valid UTF-8."
            )
        }

        let portable =
            try portableCustomTemplateConfiguration(

                in: configuration,

                source: source
            )

        let destination =
            customVMTemplateDirectory(

                root: root,

                id: template.id
            )

        guard try identityIfPresent(destination) == nil else {

            throw templateFailure(
                "The template destination already exists."
            )
        }

        // Use the same filesystem for staging and
        // publication so the final rename is atomic.

        let workspace = root.appendingPathComponent(

            ".MacBox-Template-" + UUID().uuidString,

            isDirectory: true
        )

        try fm.createDirectory(

            at: workspace,

            withIntermediateDirectories: false,

            attributes: [
                .posixPermissions: 0o700
            ]
        )

        let workspaceIdentity =
            try publicationIdentity(workspace)

        defer {

            if let identity =
                try? publicationIdentity(workspace),

               identity == workspaceIdentity {

                try? fm.removeItem(at: workspace)
            }
        }

        let staged = workspace
            .appendingPathComponent(
                "Template",
                isDirectory: true
            )

        // Reuse our tested selective copying
        // mechanism. Only referenced shaders
        // will be copied from the source VM.

        try stageConfigurationOnlyDuplicate(

            source: source,

            destination: destination,

            staged: staged,

            preparedConfiguration: portable
        )

        // These directories are created empty by
        // the existing configuration copy helper.
        // They are not needed in a stored template.

        for folder in [
            "disks",
            "printer",
            "screenshots"
        ] {

            let directory = staged
                .appendingPathComponent(folder)

            guard try fm.contentsOfDirectory(
                atPath: directory.path
            ).isEmpty else {

                throw templateFailure(
                    "Unexpected files in template staging."
                )
            }

            try fm.removeItem(at: directory)
        }

        let stagedConfiguration = staged
            .appendingPathComponent("86box.cfg")

        try Data(portable.utf8).write(

            to: stagedConfiguration,

            options: .withoutOverwriting
        )

        let encoder = JSONEncoder()

        encoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys
        ]

        let metadata = try encoder.encode(template)

        let stagedMetadata = staged
            .appendingPathComponent("Template.json")

        try metadata.write(

            to: stagedMetadata,

            options: .withoutOverwriting
        )

        // Validate the staged template before
        // making it available to the application.

        guard try readFolderRenameFile(
                  stagedConfiguration
              ) == Data(portable.utf8),

              try readFolderRenameFile(
                  stagedMetadata
              ) == metadata,

              try portableCustomTemplateConfiguration(

                in: portable,

                source: staged

              ) == portable else {

            throw templateFailure(
                "The staged template could not be verified."
            )
        }

        guard try publicationIdentity(source) ==
                sourceIdentity,

              try readFolderRenameFile(sourceConfig) ==
                originalConfiguration else {

            throw templateFailure(
                "The original VM changed during template creation."
            )
        }

        // Publish exclusively. Never replace an
        // existing custom template directory.

        try exclusiveRename(

            from: staged,

            to: destination
        )

        NSLog(

            "MacBox: Saved custom VM template %@.",

            template.name
        )

        return template
    }
}

// MARK: - VM duplication transactions

extension VMStorageRelocationPlan {

    enum DuplicationMode {

        case full
        case configurationOnly
    }

    struct CustomTemplateCreation {

    let root: URL
    let id: UUID
    let vm: VM
}

    enum DuplicationCheckpoint {

        case journalSaved
        case directoryPublished
        case registrationSaved
    }

    private struct DuplicationJournal: Codable {

        let format: Int

        // Optional for compatibility with existing
        // duplication recovery journals.

        let templateCreation: Bool?

        let library: String

        let source: String

        let destination: String

        let workspace: String

        let workspaceIdentity: PublicationIdentity

        let stagedIdentity: PublicationIdentity

        let originalRegistry: Data

        let updatedRegistry: Data

        let updatedConfiguration: Data
    }

    private static func validateTemplateVMDestination(
        library: URL,
        destination: URL,
        managementLab: Bool
    ) throws {

        try requireDirectory(library)

        let parent = managementLab

            ? library.appendingPathComponent(
                "VM-Management-Lab",
                isDirectory: true
            )

            : library

        try requireDirectory(parent)

        guard destination.deletingLastPathComponent().path ==
                parent.path else {

            throw templateFailure(
                "The new VM must be inside the configured VM library."
            )
        }

        let prefix = "VM-"

        let filename = destination.lastPathComponent

        guard filename.hasPrefix(prefix),

            let id = UUID(
                uuidString: String(
                    filename.dropFirst(prefix.count)
                )
            ),

            filename == prefix + id.uuidString else {

            throw templateFailure(
                "Invalid custom template VM destination."
            )
        }
    }

    private static func templateCreationCandidate(
        vms: [VM],
        newVM: VM,
        destination: URL
    ) throws -> [VM] {

        guard let name = newVM.name,

            !name.isEmpty,

            name.count <= 32,

            name == name.trimmingCharacters(
                in: .whitespacesAndNewlines
            ),

            !name.unicodeScalars.contains(where: {

                CharacterSet.controlCharacters
                    .contains($0)

            }),

            newVM.path == nil else {

            throw templateFailure(
                "Enter a valid name for the new virtual machine."
            )
        }

        guard !vms.contains(where: {

            ($0.name ?? "")
                .precomposedStringWithCanonicalMapping

                .caseInsensitiveCompare(

                    name.precomposedStringWithCanonicalMapping

                ) == .orderedSame

        }) else {

            throw templateFailure(
                "A virtual machine with this name already exists."
            )
        }

        for existing in vms {

            guard let path = existing.path,

                path.hasPrefix("/") else {

                throw templateFailure(
                    "The existing VM registry contains an invalid path."
                )
            }

            let registered = URL(
                fileURLWithPath: path,
                isDirectory: true
            ).standardizedFileURL

            guard !contains(registered, destination),

                !contains(destination, registered) else {

                throw templateFailure(
                    "The new VM destination overlaps a registered virtual machine."
                )
            }
        }

        var created = newVM

        created.path = destination.path

        var candidate = vms

        candidate.append(created)

        return candidate
    }

    // Resolve portable template shader references
    // into absolute paths belonging to the new VM.

    private static func prepareVMFromCustomTemplate(
        in configuration: String,
        source: URL,
        destination: URL
    ) throws -> String {

        let portable =
            try portableCustomTemplateConfiguration(
                in: configuration,
                source: source
            )

        guard portable == configuration else {

            throw templateFailure(
                "The stored template configuration is no longer valid."
            )
        }

        let shaderKeys = try NSRegularExpression(
            pattern: #"^(?:video_gl_shader|shader[0-9]+)$"#
        )

        let shaderRoot = destination
            .appendingPathComponent(
                "shaders",
                isDirectory: true
            )

        var result: [String] = []

        for line in portable.components(
            separatedBy: "\n"
        ) {

            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            guard !trimmed.hasPrefix("#"),

                !trimmed.hasPrefix(";"),

                let equals = trimmed.firstIndex(
                    of: "="
                ) else {

                result.append(line)

                continue
            }

            let key = String(
                trimmed[..<equals]
            ).trimmingCharacters(
                in: .whitespaces
            ).lowercased()

            guard shaderKeys.firstMatch(

                in: key,

                range: NSRange(
                    location: 0,
                    length: (key as NSString).length
                )

            ) != nil else {

                result.append(line)

                continue
            }

            let value = String(

                trimmed[
                    trimmed.index(after: equals)...
                ]

            ).trimmingCharacters(
                in: .whitespaces
            )

            guard !value.isEmpty else {

                result.append(line)

                continue
            }

            guard value.hasPrefix("shaders/"),

                !value.split(separator: "/").contains("..") else {

                throw templateFailure(
                    "Invalid portable shader reference: \(value)"
                )
            }

            let target = destination
                .appendingPathComponent(value)
                .standardizedFileURL

            guard target.path.hasPrefix(
                    shaderRoot.path + "/"
                ),

                target.pathExtension.lowercased() == "glsl",

                target.path.utf8.count <= 500 else {

                throw templateFailure(
                    "Invalid shader destination: \(target.path)"
                )
            }

            result.append(
                "\(key) = \(target.path)"
            )
        }

        return result.joined(
            separator: "\n"
        )
    }

    private static func duplicateCandidate(
        vms: [VM],
        row: Int,
        newName: String,
        source: URL,
        destination: URL
    ) throws -> [VM] {

        guard vms.indices.contains(row),

              let path = vms[row].path,

              path.hasPrefix("/"),

              URL(
                fileURLWithPath: path
              ).standardizedFileURL.path ==
                source.path else {

            throw duplicationFailure(
                "The source virtual machine is no longer available."
            )
        }

        guard !newName.isEmpty,

              newName == newName.trimmingCharacters(
                in: .whitespacesAndNewlines
              ),

              newName.count <= 32,

              !newName.unicodeScalars.contains(where: {

                  CharacterSet.controlCharacters
                      .contains($0)

              }) else {

            throw duplicationFailure(
                "Enter a valid virtual machine name of up to 32 characters."
            )
        }

        guard !vms.contains(where: {

            ($0.name ?? "")
                .precomposedStringWithCanonicalMapping
                .caseInsensitiveCompare(
                    newName.precomposedStringWithCanonicalMapping
                ) == .orderedSame

        }) else {

            throw duplicationFailure(
                "A virtual machine with this name already exists."
            )
        }

        // Reuse the existing registered-path
        // overlap and uniqueness checks.

        _ = try folderRenameCandidate(

            vms: vms,

            source: source,

            destination: destination
        )

        // VM is a value type. Preserve every
        // existing property, including fullScreen.

        var duplicate = vms[row]

        duplicate.name = newName

        duplicate.path = destination.path

        var candidate = vms

        candidate.append(duplicate)

        return candidate
    }

    // Calculate a resource digest without loading
    // the complete file into memory.

    private static func duplicationResourceDigest(
        _ url: URL
    ) throws -> Data {

        let handle = try FileHandle(
            forReadingFrom: url
        )

        defer {
            try? handle.close()
        }

        var hasher = SHA256()

        while let block = try handle.read(
            upToCount: 1024 * 1024
        ), !block.isEmpty {

            hasher.update(data: block)
        }

        return Data(hasher.finalize())
    }

    // Construct a new VM directory containing only
    // required configuration resources.
    //
    // Never copy the complete source directory when
    // creating a configuration-only duplicate.

    private static func stageConfigurationOnlyDuplicate(
        source: URL,
        destination: URL,
        staged: URL,
        preparedConfiguration: String
    ) throws {

        let fm = FileManager.default

        let source = source.standardizedFileURL

        let destination =
            destination.standardizedFileURL

        let destinationShaders = destination
            .appendingPathComponent(
                "shaders",
                isDirectory: true
            )

        let shaderKeys = try NSRegularExpression(
            pattern: #"^(?:video_gl_shader|shader[0-9]+)$"#
        )

        var requiredResources = Set<String>()

        // Derive the required resource list from
        // the already validated configuration.

        for line in preparedConfiguration.components(
            separatedBy: "\n"
        ) {

            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            guard !trimmed.hasPrefix("#"),

                !trimmed.hasPrefix(";"),

                let equals = trimmed.firstIndex(
                    of: "="
                ) else {

                continue
            }

            let key = String(
                trimmed[..<equals]
            )
            .trimmingCharacters(
                in: .whitespaces
            )
            .lowercased()

            guard shaderKeys.firstMatch(

                in: key,

                range: NSRange(
                    location: 0,
                    length: (key as NSString).length
                )

            ) != nil else {

                continue
            }

            let value = String(

                trimmed[
                    trimmed.index(after: equals)...
                ]

            ).trimmingCharacters(
                in: .whitespaces
            )

            guard !value.isEmpty else {

                continue
            }

            let resource = URL(

                fileURLWithPath:

                    value.hasPrefix("/")
                        ? value
                        : destination.path + "/" + value

            ).standardizedFileURL

            guard resource.path.hasPrefix(
                    destinationShaders.path + "/"
                ),

                resource.pathExtension.lowercased()
                    == "glsl",

                !value.split(separator: "/")
                    .contains("..") else {

                throw duplicationFailure(
                    "Unsafe configuration-only resource: \(value)"
                )
            }

            let relativePath = String(

                resource.path.dropFirst(
                    destination.path.count + 1
                )
            )

            requiredResources.insert(relativePath)
        }

        // Create the standard empty VM directory
        // structure without copying any source data.

        try fm.createDirectory(

            at: staged,

            withIntermediateDirectories: false,

            attributes: [
                .posixPermissions: 0o700
            ]
        )

        for name in [

            "disks",

            "printer",

            "screenshots",

            "shaders"

        ] {

            try fm.createDirectory(

                at: staged.appendingPathComponent(
                    name,
                    isDirectory: true
                ),

                withIntermediateDirectories: false
            )
        }

        // Copy only shader files explicitly referenced
        // by the prepared configuration.

        for relativePath in requiredResources.sorted() {

            let original = source
                .appendingPathComponent(relativePath)
                .standardizedFileURL

            let copied = staged
                .appendingPathComponent(relativePath)
                .standardizedFileURL

            let sourceShaders = source
                .appendingPathComponent("shaders")

            guard original.path.hasPrefix(
                    sourceShaders.path + "/"
                ),

                original.path ==
                    original.resolvingSymlinksInPath().path,

                let attributes =
                    try? fm.attributesOfItem(
                        atPath: original.path
                    ),

                attributes[.type] as? FileAttributeType ==
                    .typeRegular else {

                throw duplicationFailure(
                    "Missing or unsafe shader resource: \(relativePath)"
                )
            }

            let originalIdentity =
                try publicationIdentity(original)

            let originalDigest =
                try duplicationResourceDigest(original)

            try fm.createDirectory(

                at: copied.deletingLastPathComponent(),

                withIntermediateDirectories: true
            )

            try fm.copyItem(

                at: original,

                to: copied
            )

            guard try duplicationResourceDigest(copied) ==
                    originalDigest,

                try duplicationResourceDigest(original) ==
                    originalDigest,

                try publicationIdentity(original) ==
                    originalIdentity,

                try publicationIdentity(copied) !=
                    originalIdentity else {

                throw duplicationFailure(
                    "Configuration resource verification failed: \(relativePath)"
                )
            }
        }
    }

    static func hasPendingVMDuplication(
        recordURL: URL
    ) throws -> Bool {

        try identityIfPresent(recordURL) != nil
    }

    @discardableResult
    static func duplicateVMDirectory(
        library: URL,
        vms: [VM],
        row: Int?,
        newName: String,
        destination: URL,
        recordURL: URL,
        managementLab: Bool = false,
        mode: DuplicationMode = .full,
        templateCreation: CustomTemplateCreation? = nil,
        checkpoint: ((DuplicationCheckpoint) throws -> Void)? = nil
    ) throws -> [VM] {

        let fm = FileManager.default

        let library = library.standardizedFileURL

        let destination =
            destination.standardizedFileURL

        try requireDirectory(
            recordURL.deletingLastPathComponent()
        )

        guard try !hasPendingVMDuplication(
            recordURL: recordURL
        ) else {

            throw duplicationFailure(
                "An interrupted VM duplication requires recovery."
            )
        }

        let source: URL
        let candidate: [VM]

        if let creation = templateCreation {

            guard row == nil,

                mode == .configurationOnly,

                creation.vm.name == newName else {

                throw templateFailure(
                    "Invalid custom template creation request."
                )
            }

            let templateRoot =
                creation.root.standardizedFileURL

            _ = try loadCustomVMTemplate(

                root: templateRoot,

                id: creation.id
            )

            source = customVMTemplateDirectory(

                root: templateRoot,

                id: creation.id

            ).standardizedFileURL

            guard !contains(library, source),

                !contains(source, library) else {

                throw templateFailure(
                    "The stored template must be independent of the active VM library."
                )
            }

            try validateTemplateVMDestination(

                library: library,

                destination: destination,

                managementLab: managementLab
            )

            candidate = try templateCreationCandidate(

                vms: vms,

                newVM: creation.vm,

                destination: destination
            )

        } else {

            guard let row = row,

                vms.indices.contains(row),

                let registeredPath = vms[row].path,

                registeredPath.hasPrefix("/") else {

                throw duplicationFailure(
                    "The selected virtual machine is unavailable."
                )
            }

            source = URL(

                fileURLWithPath: registeredPath,

                isDirectory: true

            ).standardizedFileURL

            try validateFolderRenamePaths(

                library: library,

                source: source,

                destination: destination,

                managementLab: managementLab
            )

            candidate = try duplicateCandidate(

                vms: vms,

                row: row,

                newName: newName,

                source: source,

                destination: destination
            )
        }

        let parent =
            destination.deletingLastPathComponent()

        let existingNames = try fm.contentsOfDirectory(
            atPath: parent.path
        )

        guard !existingNames.contains(where: {

            $0.precomposedStringWithCanonicalMapping
                .caseInsensitiveCompare(

                    destination.lastPathComponent
                        .precomposedStringWithCanonicalMapping

                ) == .orderedSame

        }),

        try identityIfPresent(destination) == nil else {

            throw duplicationFailure(
                "The duplicate destination already exists."
            )
        }

        let registryURL = library
            .appendingPathComponent("Config")

        let originalRegistry =
            try readFolderRenameFile(registryURL)

        let savedVMs = try JSONDecoder().decode(

            [VM].self,

            from: originalRegistry
        )

        guard try encodeVMRegistry(savedVMs) ==
                encodeVMRegistry(vms) else {

            throw duplicationFailure(
                "The saved registry differs from the current VM list."
            )
        }

        let updatedRegistry =
            try encodeVMRegistry(candidate)

        try inspectFolderRenameTree(source)

        let sourceIdentity =
            try publicationIdentity(source)

        let sourceConfig = source
            .appendingPathComponent("86box.cfg")

        let originalConfiguration =
            try readFolderRenameFile(sourceConfig)

        guard let configuration = String(

            data: originalConfiguration,

            encoding: .utf8

        ) else {

            throw duplicationFailure(
                "The source configuration is not valid UTF-8."
            )
        }

        let prepared: String

        if templateCreation != nil {

            prepared =
                try prepareVMFromCustomTemplate(

                    in: configuration,

                    source: source,

                    destination: destination
                )

        } else {

            switch mode {

            case .full:

                prepared =
                    try prepareDuplicateConfiguration(

                        in: configuration,

                        source: source,

                        destination: destination
                    )

            case .configurationOnly:

                prepared =
                    try prepareConfigurationOnlyDuplicate(

                        in: configuration,

                        source: source,

                        destination: destination
                    )
            }
        }

        let updatedConfiguration =
            Data(prepared.utf8)

        // Create a private workspace on the same
        // filesystem as the destination.

        let workspace = parent.appendingPathComponent(

            ".MacBox-Duplicate-\(UUID().uuidString)",

            isDirectory: true
        )

        try fm.createDirectory(

            at: workspace,

            withIntermediateDirectories: false,

            attributes: [
                .posixPermissions: 0o700
            ]
        )

        let workspaceIdentity =
            try publicationIdentity(workspace)

        var journalPublished = false

        defer {

            // Before journal publication, only our
            // private workspace can contain partial data.

            if !journalPublished,

               let identity =
                    try? publicationIdentity(workspace),

               identity == workspaceIdentity {

                try? fm.removeItem(
                    at: workspace
                )
            }
        }

        let staged = workspace.appendingPathComponent(

            "VM",

            isDirectory: true
        )

        switch mode {

        case .full:

            // Hash the source without loading entire
            // virtual hard disks into memory.

            let before = try storageSnapshot(source)

            try fm.copyItem(

                at: source,

                to: staged
            )

            let copied = try storageSnapshot(staged)

            let after = try storageSnapshot(source)

            guard before == copied,

                before == after else {

                throw duplicationFailure(
                    "VM copy verification failed or the source changed."
                )
            }

            // Confirm the duplicate does not share file
            // identities with the original VM.

            for (relativePath, entry) in before
                where !entry.isDirectory {

                let originalFile = source
                    .appendingPathComponent(relativePath)

                let duplicateFile = staged
                    .appendingPathComponent(relativePath)

                guard try publicationIdentity(originalFile) !=
                        publicationIdentity(duplicateFile) else {

                    throw duplicationFailure(
                        "The duplicated file is not independent: \(relativePath)"
                    )
                }
            }

        case .configurationOnly:

            // Construct a fresh VM directory containing
            // only the required configuration resources.

            try stageConfigurationOnlyDuplicate(

                source: source,

                destination: destination,

                staged: staged,

                preparedConfiguration: prepared
            )
        }

        let stagedConfig = staged
            .appendingPathComponent("86box.cfg")

        // Only modify the verified staging copy.

        try updatedConfiguration.write(

            to: stagedConfig,

            options: .atomic
        )

        guard try readFolderRenameFile(stagedConfig) ==
                updatedConfiguration else {

            throw duplicationFailure(
                "The prepared duplicate configuration could not be verified."
            )
        }

        let stagedIdentity =
            try publicationIdentity(staged)

        // Verify the source and registry again
        // before publication.

        guard try publicationIdentity(source) ==
                sourceIdentity,

              try readFolderRenameFile(sourceConfig) ==
                originalConfiguration,

              try readFolderRenameFile(registryURL) ==
                originalRegistry,

              try identityIfPresent(destination) == nil else {

            throw duplicationFailure(
                "The VM or registry changed during duplication."
            )
        }

        let journal = DuplicationJournal(

            format: 1,

            templateCreation: templateCreation != nil,

            library: library.path,

            source: source.path,

            destination: destination.path,

            workspace: workspace.path,

            workspaceIdentity: workspaceIdentity,

            stagedIdentity: stagedIdentity,

            originalRegistry: originalRegistry,

            updatedRegistry: updatedRegistry,

            updatedConfiguration: updatedConfiguration
        )

        let temporaryRecord = recordURL

            .deletingLastPathComponent()

            .appendingPathComponent(
                ".MacBox-Duplication-\(UUID().uuidString)"
            )

        try JSONEncoder().encode(journal).write(

            to: temporaryRecord,

            options: .withoutOverwriting
        )

        defer {

            try? fm.removeItem(
                at: temporaryRecord
            )
        }

        try fm.setAttributes(

            [.posixPermissions: 0o600],

            ofItemAtPath: temporaryRecord.path
        )

        try exclusiveRename(

            from: temporaryRecord,

            to: recordURL
        )

        journalPublished = true

        try checkpoint?(.journalSaved)

        // Publish the fully verified duplicate.
        // Never overwrite an existing destination.

        try exclusiveRename(

            from: staged,

            to: destination
        )

        try checkpoint?(.directoryPublished)

        guard try publicationIdentity(destination) ==
                stagedIdentity,

              try readFolderRenameFile(

                destination.appendingPathComponent(
                    "86box.cfg"
                )

              ) == updatedConfiguration,

              try readFolderRenameFile(registryURL) ==
                originalRegistry else {

            throw duplicationFailure(
                "The published duplicate could not be verified."
            )
        }

        // Atomic registry persistence is the
        // duplication transaction's commit point.

        try updatedRegistry.write(

            to: registryURL,

            options: .atomic
        )

        try checkpoint?(.registrationSaved)

        guard try readFolderRenameFile(registryURL) ==
                updatedRegistry else {

            throw duplicationFailure(
                "The duplicate registration could not be verified."
            )
        }

        try fm.removeItem(at: recordURL)

        // Remove the workspace only if empty.

        _ = workspace.path.withCString {

            Darwin.rmdir($0)
        }

        return candidate
    }

    // Recover interrupted duplication without
    // modifying or removing the original VM.

    @discardableResult
    static func recoverVMDuplication(
        library: URL,
        recordURL: URL,
        managementLab: Bool = false
    ) throws -> Bool {

        let fm = FileManager.default

        guard try hasPendingVMDuplication(
            recordURL: recordURL
        ) else {

            return false
        }

        let library = library.standardizedFileURL

        let journal = try JSONDecoder().decode(

            DuplicationJournal.self,

            from: readFolderRenameFile(recordURL)
        )

        guard journal.format == 1,

              journal.library == library.path,

              journal.source.hasPrefix("/"),

              journal.destination.hasPrefix("/"),

              journal.workspace.hasPrefix("/") else {

            throw duplicationFailure(
                "The duplication recovery journal is inconsistent."
            )
        }

        let source = URL(

            fileURLWithPath: journal.source,

            isDirectory: true

        ).standardizedFileURL

        let destination = URL(

            fileURLWithPath: journal.destination,

            isDirectory: true

        ).standardizedFileURL

        let workspace = URL(

            fileURLWithPath: journal.workspace,

            isDirectory: true

        ).standardizedFileURL

        guard source.path == journal.source,

              destination.path == journal.destination,

              workspace.path == journal.workspace else {

            throw duplicationFailure(
                "Invalid duplication recovery paths."
            )
        }

        let isTemplateCreation =
            journal.templateCreation == true

        if isTemplateCreation {

            guard !contains(library, source),

                !contains(source, library) else {

                throw templateFailure(
                    "Invalid template creation recovery source."
                )
            }

            try validateTemplateVMDestination(

                library: library,

                destination: destination,

                managementLab: managementLab
            )

        } else {

            try validateFolderRenamePaths(

                library: library,

                source: source,

                destination: destination,

                managementLab: managementLab
            )
        }

        let prefix = ".MacBox-Duplicate-"

        let workspaceName =
            workspace.lastPathComponent

        guard workspace.deletingLastPathComponent().path ==
                destination.deletingLastPathComponent().path,

              workspaceName.hasPrefix(prefix),

              UUID(
                uuidString: String(
                    workspaceName.dropFirst(prefix.count)
                )
              ) != nil else {

            throw duplicationFailure(
                "The duplication workspace is invalid."
            )
        }

        try requireDirectory(workspace)

        guard try publicationIdentity(workspace) ==
                journal.workspaceIdentity else {

            throw duplicationFailure(
                "The duplication workspace identity changed."
            )
        }

        let originalVMs = try JSONDecoder().decode(

            [VM].self,

            from: journal.originalRegistry
        )

        let updatedVMs = try JSONDecoder().decode(

            [VM].self,

            from: journal.updatedRegistry
        )

        guard let duplicate = updatedVMs.last,

            let duplicateName = duplicate.name,

            updatedVMs.count ==
                originalVMs.count + 1 else {

            throw duplicationFailure(
                "The recovery registry is invalid."
            )
        }

        let expectedVMs: [VM]

        if isTemplateCreation {

            guard duplicate.path == destination.path else {

                throw templateFailure(
                    "The recovered VM destination is invalid."
                )
            }

            var requestedVM = duplicate

            requestedVM.path = nil

            expectedVMs =
                try templateCreationCandidate(

                    vms: originalVMs,

                    newVM: requestedVM,

                    destination: destination
                )

        } else {

            guard let row = originalVMs.firstIndex(where: {

                $0.path == source.path

            }) else {

                throw duplicationFailure(
                    "The original VM registration is missing."
                )
            }

            expectedVMs = try duplicateCandidate(

                vms: originalVMs,

                row: row,

                newName: duplicateName,

                source: source,

                destination: destination
            )
        }

        guard try encodeVMRegistry(expectedVMs) ==
                journal.updatedRegistry else {

            throw duplicationFailure(
                "Unexpected VM registration changes in the journal."
            )
        }

        let registryURL = library
            .appendingPathComponent("Config")

        let currentRegistry =
            try readFolderRenameFile(registryURL)

        let staged = workspace.appendingPathComponent(

            "VM",

            isDirectory: true
        )

        let stagedIdentity =
            try identityIfPresent(staged)

        let destinationIdentity =
            try identityIfPresent(destination)

        if currentRegistry == journal.updatedRegistry {

            // Registration was committed. Retain
            // the verified published duplicate.

            guard stagedIdentity == nil,

                  destinationIdentity ==
                    journal.stagedIdentity else {

                throw duplicationFailure(
                    "The committed duplicate cannot be identified safely."
                )
            }

            try requireDirectory(destination)

            guard try readFolderRenameFile(

                destination.appendingPathComponent(
                    "86box.cfg"
                )

            ) == journal.updatedConfiguration else {

                throw duplicationFailure(
                    "The committed duplicate configuration changed."
                )
            }

            try fm.removeItem(at: recordURL)

            _ = workspace.path.withCString {

                Darwin.rmdir($0)
            }

            NSLog(
                "MacBox: Completed interrupted VM duplication."
            )

        } else if currentRegistry ==
                    journal.originalRegistry {

            // Registration was not committed.
            // Withdraw the published copy if necessary.

            if stagedIdentity == journal.stagedIdentity,

               destinationIdentity != journal.stagedIdentity {

                try requireDirectory(staged)

            } else if stagedIdentity == nil,

                      destinationIdentity ==
                        journal.stagedIdentity {

                try requireDirectory(destination)

                try exclusiveRename(

                    from: destination,

                    to: staged
                )

            } else {

                throw duplicationFailure(
                    "The uncommitted duplicate cannot be identified safely."
                )
            }

            // Keep uncommitted copies in the private
            // workspace rather than automatically
            // deleting potentially recoverable data.

            try fm.removeItem(at: recordURL)

            NSLog(

                "MacBox: Rolled back interrupted VM duplication. Retained copy: %@",

                staged.path
            )

        } else {

            throw duplicationFailure(
                "The VM registry changed independently of the interrupted duplication."
            )
        }

        return true
    }
}

// MARK: - Individual VM folder rename transactions

extension VMStorageRelocationPlan {

    enum FolderRenameCheckpoint {

        case journalSaved
        case directoryRenamed
        case configurationSaved
        case registrationSaved
    }

    private struct FolderRenameJournal: Codable {

        let format: Int

        let library: String

        let source: String
        let destination: String

        let identity: PublicationIdentity

        let originalRegistry: Data
        let updatedRegistry: Data

        let originalConfiguration: Data
        let updatedConfiguration: Data
    }

    private static func folderRenameFailure(
        _ message: String
    ) -> NSError {

        NSError(
            domain: "MacBox.VMFolderRename",
            code: 2,
            userInfo: [
                NSLocalizedDescriptionKey: message
            ]
        )
    }

    private static func encodeVMRegistry(
        _ vms: [VM]
    ) throws -> Data {

        let encoder = JSONEncoder()

        encoder.outputFormatting = [.sortedKeys]

        return try encoder.encode(vms)
    }

    private static func readFolderRenameFile(
        _ url: URL
    ) throws -> Data {

        let fm = FileManager.default

        guard url.path ==
                url.resolvingSymlinksInPath().path,

              let attributes =
                try? fm.attributesOfItem(
                    atPath: url.path
                ),

              attributes[.type] as? FileAttributeType ==
                .typeRegular else {

            throw folderRenameFailure(
                "Missing or unsafe configuration file: \(url.path)"
            )
        }

        return try Data(contentsOf: url)
    }

    private static func validateFolderRenameName(
        _ name: String
    ) throws {

        guard !name.isEmpty,

              name == name.trimmingCharacters(
                in: .whitespacesAndNewlines
              ),

              !name.hasPrefix("."),

              name.utf8.count <= 255,

              !name.contains("/"),

              !name.contains("\\"),

              !name.contains(":"),

              !name.unicodeScalars.contains(where: {

                  CharacterSet.controlCharacters
                      .contains($0)

              }) else {

            throw folderRenameFailure(
                "The proposed VM folder name is invalid."
            )
        }
    }

    private static func validateFolderRenamePaths(
        library: URL,
        source: URL,
        destination: URL,
        managementLab: Bool
    ) throws {

        try requireDirectory(library)

        let permittedParent: URL

        if managementLab {

            permittedParent = library
                .appendingPathComponent(
                    "VM-Management-Lab",
                    isDirectory: true
                )

        } else {

            permittedParent = library
        }

        try requireDirectory(permittedParent)

        try validateFolderRenameName(
            destination.lastPathComponent
        )

        guard source.deletingLastPathComponent().path ==
                permittedParent.path,

              destination.deletingLastPathComponent().path ==
                permittedParent.path,

              source.path.caseInsensitiveCompare(
                destination.path
              ) != .orderedSame else {

            throw folderRenameFailure(
                "Only distinct VM folders within the permitted storage directory can be renamed."
            )
        }
    }

    private static func inspectFolderRenameTree(
        _ root: URL
    ) throws {

        let fm = FileManager.default

        try requireDirectory(root)

        var enumerationError: Error?

        guard let entries = fm.enumerator(

            at: root,

            includingPropertiesForKeys: nil,

            options: [],

            errorHandler: { _, error in

                enumerationError = error

                return false
            }

        ) else {

            throw folderRenameFailure(
                "Unable to inspect the VM directory."
            )
        }

        for case let rawEntry as URL in entries {

        let attributes =
            try fm.attributesOfItem(
                atPath: rawEntry.path
            )

        let type =
            attributes[.type] as? FileAttributeType

        // Standardise enumerated paths consistently with
        // the existing storage relocation implementation.

        let entry = rawEntry.standardizedFileURL

        guard entry.path ==
                entry.resolvingSymlinksInPath().path,

            type == .typeDirectory ||
                type == .typeRegular else {

            throw folderRenameFailure(
                "Unsupported file or symbolic link: \(entry.path)"
            )
        }
    }

        if let error = enumerationError {

            throw error
        }
    }

    private static func folderRenameCandidate(
        vms: [VM],
        source: URL,
        destination: URL
    ) throws -> [VM] {

        var candidate = vms

        var matchingRow: Int?

        for (row, vm) in vms.enumerated() {

            guard let path = vm.path,

                  path.hasPrefix("/") else {

                throw folderRenameFailure(
                    "A registered VM has an invalid storage path."
                )
            }

            let registered = URL(
                fileURLWithPath: path,
                isDirectory: true
            ).standardizedFileURL

            if registered.path == source.path {

                guard matchingRow == nil else {

                    throw folderRenameFailure(
                        "The source VM is registered more than once."
                    )
                }

                matchingRow = row

                continue
            }

            guard !contains(source, registered),

                  !contains(registered, source),

                  !contains(destination, registered),

                  !contains(registered, destination) else {

                throw folderRenameFailure(
                    "Another registered VM overlaps the source or destination folder."
                )
            }
        }

        guard let row = matchingRow else {

            throw folderRenameFailure(
                "The source virtual machine is not registered."
            )
        }

        // Preserve every property except the VM path.

        candidate[row].path = destination.path

        return candidate
    }

    // Perform the transaction. If an error occurs after
    // journal publication, the caller must invoke recovery
    // before allowing any further VM library operations.

    @discardableResult
    static func renameVMFolder(
        library: URL,
        vms: [VM],
        row: Int,
        newName: String,
        recordURL: URL,
        managementLab: Bool = false,
        checkpoint: ((FolderRenameCheckpoint) throws -> Void)? = nil
    ) throws -> [VM] {

        let fm = FileManager.default

        let library = library.standardizedFileURL

        try requireDirectory(
            recordURL.deletingLastPathComponent()
        )

        guard try identityIfPresent(recordURL) == nil else {

            throw folderRenameFailure(
                "An interrupted VM folder rename requires recovery."
            )
        }

        guard vms.indices.contains(row),

              let registeredPath = vms[row].path,

              registeredPath.hasPrefix("/") else {

            throw folderRenameFailure(
                "The selected VM is no longer available."
            )
        }

        try validateFolderRenameName(newName)

        let source = URL(
            fileURLWithPath: registeredPath,
            isDirectory: true
        ).standardizedFileURL

        let destination = source
            .deletingLastPathComponent()
            .appendingPathComponent(
                newName,
                isDirectory: true
            )

        try validateFolderRenamePaths(
            library: library,
            source: source,
            destination: destination,
            managementLab: managementLab
        )

        try inspectFolderRenameTree(source)

        let sourceIdentity =
            try publicationIdentity(source)

        let existingNames = try fm.contentsOfDirectory(
            atPath: source
                .deletingLastPathComponent().path
        )

        guard !existingNames.contains(where: {

            $0.precomposedStringWithCanonicalMapping
                .caseInsensitiveCompare(
                    newName.precomposedStringWithCanonicalMapping
                ) == .orderedSame

        }),

        try identityIfPresent(destination) == nil else {

            throw folderRenameFailure(
                "The proposed destination already exists."
            )
        }

        let registryURL = library.appendingPathComponent(
            "Config"
        )

        let originalRegistry =
            try readFolderRenameFile(registryURL)

        let registeredVMs = try JSONDecoder().decode(
            [VM].self,
            from: originalRegistry
        )

        guard try encodeVMRegistry(registeredVMs) ==
                encodeVMRegistry(vms) else {

            throw folderRenameFailure(
                "The saved VM registry differs from the current VM list."
            )
        }

        let candidate = try folderRenameCandidate(
            vms: vms,
            source: source,
            destination: destination
        )

        let updatedRegistry =
            try encodeVMRegistry(candidate)

        let configurationURL =
            source.appendingPathComponent(
                "86box.cfg"
            )

        let originalConfiguration =
            try readFolderRenameFile(configurationURL)

        guard let originalText = String(
            data: originalConfiguration,
            encoding: .utf8
        ) else {

            throw folderRenameFailure(
                "The VM configuration is not valid UTF-8."
            )
        }

        let updatedText =
            try rewriteFolderRenameReferences(

                in: originalText,

                originalVM: source,

                source: source,

                destination: destination
            )

        let updatedConfiguration =
            Data(updatedText.utf8)

        // Check every other registered VM before
        // changing any filesystem contents.

        for (index, vm) in vms.enumerated()
            where index != row {

            guard let path = vm.path else {

                throw folderRenameFailure(
                    "Another VM has no registered storage path."
                )
            }

            let other = URL(
                fileURLWithPath: path,
                isDirectory: true
            ).standardizedFileURL

            try requireDirectory(other)

            let data = try readFolderRenameFile(
                other.appendingPathComponent("86box.cfg")
            )

            guard let text = String(
                data: data,
                encoding: .utf8
            ) else {

                throw folderRenameFailure(
                    "Cannot validate another VM's configuration."
                )
            }

            _ = try rewriteFolderRenameReferences(

                in: text,

                originalVM: other,

                source: source,

                destination: destination
            )
        }

        // Prepare the complete recovery information
        // before performing any directory rename.

        let journal = FolderRenameJournal(

            format: 1,

            library: library.path,

            source: source.path,

            destination: destination.path,

            identity: sourceIdentity,

            originalRegistry: originalRegistry,

            updatedRegistry: updatedRegistry,

            originalConfiguration: originalConfiguration,

            updatedConfiguration: updatedConfiguration
        )

        let temporaryRecord = recordURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                ".MacBox-FolderRename-\(UUID().uuidString)"
            )

        try JSONEncoder().encode(journal).write(

            to: temporaryRecord,

            options: .withoutOverwriting
        )

        defer {

            try? fm.removeItem(
                at: temporaryRecord
            )
        }

        try fm.setAttributes(

            [.posixPermissions: 0o600],

            ofItemAtPath: temporaryRecord.path
        )

        // Revalidate the original data immediately
        // before publishing the recovery journal.

        guard try publicationIdentity(source) ==
                sourceIdentity,

              try readFolderRenameFile(registryURL) ==
                originalRegistry,

              try readFolderRenameFile(configurationURL) ==
                originalConfiguration,

              try identityIfPresent(destination) == nil else {

            throw folderRenameFailure(
                "The VM or its destination changed during preparation."
            )
        }

        try exclusiveRename(

            from: temporaryRecord,

            to: recordURL
        )

        try checkpoint?(.journalSaved)

        // No destination overwrite is permitted,
        // even if a collision occurs after validation.

        try exclusiveRename(

            from: source,

            to: destination
        )

        try checkpoint?(.directoryRenamed)

        guard try publicationIdentity(destination) ==
                sourceIdentity else {

            throw folderRenameFailure(
                "The renamed VM directory could not be identified."
            )
        }

        let renamedConfigurationURL = destination
            .appendingPathComponent("86box.cfg")

        guard try readFolderRenameFile(
            renamedConfigurationURL
        ) == originalConfiguration else {

            throw folderRenameFailure(
                "The VM configuration changed during renaming."
            )
        }

        if originalConfiguration != updatedConfiguration {

            try updatedConfiguration.write(

                to: renamedConfigurationURL,

                options: .atomic
            )
        }

        guard try readFolderRenameFile(
            renamedConfigurationURL
        ) == updatedConfiguration else {

            throw folderRenameFailure(
                "The renamed VM configuration could not be verified."
            )
        }

        try checkpoint?(.configurationSaved)

        guard try readFolderRenameFile(registryURL) ==
                originalRegistry else {

            throw folderRenameFailure(
                "The VM registry changed during renaming."
            )
        }

        // The atomic registry replacement is the
        // transaction's commit point.

        try updatedRegistry.write(

            to: registryURL,

            options: .atomic
        )

        try checkpoint?(.registrationSaved)

        guard try readFolderRenameFile(registryURL) ==
                updatedRegistry else {

            throw folderRenameFailure(
                "The updated VM registration could not be verified."
            )
        }

        try fm.removeItem(at: recordURL)

        return candidate
    }

    // Detect an existing recovery journal, including
    // dangling symbolic links and unexpected access errors.

    static func hasPendingVMFolderRename(
        recordURL: URL
    ) throws -> Bool {

        try identityIfPresent(recordURL) != nil
    }

    // Recover an interrupted transaction before
    // loading or modifying the VM registry.

    @discardableResult
    static func recoverVMFolderRename(
        library: URL,
        recordURL: URL,
        managementLab: Bool = false
    ) throws -> Bool {

        let fm = FileManager.default

        guard try identityIfPresent(recordURL) != nil else {

            return false
        }

        let library = library.standardizedFileURL

        let journal = try JSONDecoder().decode(

            FolderRenameJournal.self,

            from: readFolderRenameFile(recordURL)
        )

        guard journal.format == 1,

              journal.library == library.path,

              journal.source.hasPrefix("/"),

              journal.destination.hasPrefix("/") else {

            throw folderRenameFailure(
                "The folder rename recovery journal is inconsistent."
            )
        }

        let source = URL(
            fileURLWithPath: journal.source,
            isDirectory: true
        ).standardizedFileURL

        let destination = URL(
            fileURLWithPath: journal.destination,
            isDirectory: true
        ).standardizedFileURL

        guard source.path == journal.source,

              destination.path == journal.destination else {

            throw folderRenameFailure(
                "The recovery journal contains invalid paths."
            )
        }

        try validateFolderRenamePaths(

            library: library,

            source: source,

            destination: destination,

            managementLab: managementLab
        )

        // Validate that the journal changes only
        // the registered path of the intended VM.

        let originalVMs = try JSONDecoder().decode(

            [VM].self,

            from: journal.originalRegistry
        )

        let expectedVMs = try folderRenameCandidate(

            vms: originalVMs,

            source: source,

            destination: destination
        )

        guard try encodeVMRegistry(expectedVMs) ==
                journal.updatedRegistry else {

            throw folderRenameFailure(
                "The recovery registry contains unexpected changes."
            )
        }

        let registryURL = library.appendingPathComponent(
            "Config"
        )

        let currentRegistry =
            try readFolderRenameFile(registryURL)

        let committed: Bool

        if currentRegistry == journal.originalRegistry {

            committed = false

        } else if currentRegistry == journal.updatedRegistry {

            committed = true

        } else {

            throw folderRenameFailure(
                "The VM registry changed independently of the interrupted rename."
            )
        }

        let sourceIdentity =
            try identityIfPresent(source)

        let destinationIdentity =
            try identityIfPresent(destination)

        let currentDirectory: URL

        if sourceIdentity == journal.identity,

           destinationIdentity == nil {

            guard !committed else {

                throw folderRenameFailure(
                    "The committed VM is not at its expected destination."
                )
            }

            currentDirectory = source

        } else if sourceIdentity == nil,

                  destinationIdentity == journal.identity {

            currentDirectory = destination

        } else {

            throw folderRenameFailure(
                "The interrupted VM directory cannot be identified safely."
            )
        }

        try inspectFolderRenameTree(currentDirectory)

        let configurationURL = currentDirectory
            .appendingPathComponent("86box.cfg")

        let currentConfiguration =
            try readFolderRenameFile(configurationURL)

        guard currentConfiguration ==
                journal.originalConfiguration ||

              currentConfiguration ==
                journal.updatedConfiguration else {

            throw folderRenameFailure(
                "The VM configuration changed independently of the interrupted rename."
            )
        }

        if committed {

            // The registry was committed. Preserve
            // the renamed directory.

            if currentConfiguration !=
                journal.updatedConfiguration {

                try journal.updatedConfiguration.write(

                    to: configurationURL,

                    options: .atomic
                )
            }

            guard try readFolderRenameFile(
                configurationURL
            ) == journal.updatedConfiguration else {

                throw folderRenameFailure(
                    "Committed VM configuration recovery failed."
                )
            }

            NSLog(
                "MacBox: Completed interrupted VM folder rename."
            )

        } else {

            // The original registry remains active.
            // Restore the original configuration and
            // directory without overwriting anything.

            if currentConfiguration !=
                journal.originalConfiguration {

                try journal.originalConfiguration.write(

                    to: configurationURL,

                    options: .atomic
                )
            }

            guard try readFolderRenameFile(
                configurationURL
            ) == journal.originalConfiguration else {

                throw folderRenameFailure(
                    "Original VM configuration recovery failed."
                )
            }

            if currentDirectory.path ==
                destination.path {

                try exclusiveRename(

                    from: destination,

                    to: source
                )
            }

            guard try publicationIdentity(source) ==
                    journal.identity else {

                throw folderRenameFailure(
                    "The original VM directory could not be restored."
                )
            }

            NSLog(
                "MacBox: Rolled back interrupted VM folder rename."
            )
        }

        try fm.removeItem(at: recordURL)

        return true
    }
}

extension VMStorageRelocationPlan {

    private static func sha256(_ data: Data) -> String {

        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func retireOriginalLibrary(
        _ retirement: RetirementRecord,
        workspace: URL,
        source: URL
    ) throws {

        let fm = FileManager.default

        guard retirement.source == source.path else {
            throw publicationFailure(
                "Invalid retirement source."
            )
        }

        let identifier = String(
            workspace.lastPathComponent.dropFirst(
                ".MacBox-Relocation-".count
            )
        )

        guard UUID(uuidString: identifier) != nil else {
            throw publicationFailure(
                "Invalid relocation transaction identifier."
            )
        }

        let archive = source.appendingPathComponent(
            ".MacBox-Retired-\(identifier)",
            isDirectory: true
        )

        let metadata = archive.appendingPathComponent(
            "Retirement.json"
        )

        let original = source.appendingPathComponent(
            "Config"
        )

        let archived = archive.appendingPathComponent(
            "Config"
        )

        // This directory contains recovery metadata and
        // the previous Config, never the original VM disks.
        if try identityIfPresent(archive) == nil {

            try fm.createDirectory(
                at: archive,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        }

        try requireDirectory(archive)

        if try identityIfPresent(metadata) == nil {

            try JSONEncoder().encode(retirement).write(
                to: metadata,
                options: .atomic
            )

        } else {

            guard metadata.path ==
                    metadata.resolvingSymlinksInPath().path,
                  let attributes = try? fm.attributesOfItem(
                    atPath: metadata.path
                  ),
                  attributes[.type] as? FileAttributeType ==
                    .typeRegular,
                  try JSONDecoder().decode(
                    RetirementRecord.self,
                    from: Data(contentsOf: metadata)
                  ) == retirement else {

                throw publicationFailure(
                    "Retirement metadata conflict."
                )
            }
        }

        // Recovery is idempotent if the application
        // stopped after archiving the original Config.
        if try identityIfPresent(archived) != nil {

            guard try identityIfPresent(archived) ==
                        retirement.configIdentity,
                  try identityIfPresent(original) == nil,
                  archived.path ==
                    archived.resolvingSymlinksInPath().path,
                  sha256(try Data(contentsOf: archived)) ==
                    retirement.configDigest else {

                throw publicationFailure(
                    "Archived configuration is inconsistent."
                )
            }

            return
        }

        guard try identityIfPresent(original) ==
                    retirement.configIdentity,
              original.path ==
                original.resolvingSymlinksInPath().path,
              let attributes = try? fm.attributesOfItem(
                atPath: original.path
              ),
              attributes[.type] as? FileAttributeType ==
                .typeRegular,
              sha256(try Data(contentsOf: original)) ==
                retirement.configDigest else {

            throw publicationFailure(
                "Original configuration changed before retirement."
            )
        }

        try exclusiveRename(
            from: original,
            to: archived
        )
    }

    // A directory is recognised as a retained VM copy
    // only when its retirement record and identity match.
    private static func retainedDirectoryNames(
        in directory: URL
    ) throws -> Set<String> {

        let fm = FileManager.default

        try requireDirectory(directory)

        // Enumerate names rather than URLs to preserve
        // the validated parent directory's path representation.
        let children = try fm.contentsOfDirectory(
            atPath: directory.path
        )

        var result = Set<String>()

        for name in children {

            let archive = directory.appendingPathComponent(
                name,
                isDirectory: true
            )

            let prefix = ".MacBox-Retired-"

            guard archive.lastPathComponent.hasPrefix(prefix),
                  UUID(
                    uuidString: String(
                        archive.lastPathComponent.dropFirst(
                            prefix.count
                        )
                    )
                  ) != nil,
                  (try? requireDirectory(archive)) != nil else {

                continue
            }

            let metadata = archive
                .appendingPathComponent("Retirement.json")

            let config = archive
                .appendingPathComponent("Config")

            guard metadata.path ==
                    metadata.resolvingSymlinksInPath().path,
                  config.path ==
                    config.resolvingSymlinksInPath().path,
                  let metadataAttributes =
                    try? fm.attributesOfItem(
                        atPath: metadata.path
                    ),
                  metadataAttributes[.type]
                    as? FileAttributeType == .typeRegular,
                  let configAttributes =
                    try? fm.attributesOfItem(
                        atPath: config.path
                    ),
                  configAttributes[.type]
                    as? FileAttributeType == .typeRegular,
                  let data = try? Data(contentsOf: metadata),
                  let retirement = try? JSONDecoder().decode(
                    RetirementRecord.self,
                    from: data
                  ),
                  retirement.source == directory.path,
                  let archivedData = try? Data(contentsOf: config),
                  sha256(archivedData) ==
                    retirement.configDigest,
                  (try? identityIfPresent(config)) ==
                    retirement.configIdentity else {

                continue
            }

            for entry in retirement.directories {

                guard !entry.name.isEmpty,
                      entry.name != ".",
                      entry.name != "..",
                      !entry.name.contains("/"),
                      !entry.name.contains("\0") else {

                    continue
                }

                let candidate = directory
                    .appendingPathComponent(entry.name)

                guard (try? requireDirectory(candidate)) != nil,
                      (try? identityIfPresent(candidate)) ==
                        entry.identity else {

                    continue
                }

                result.insert(entry.name)
            }
        }

        return result
    }
}
