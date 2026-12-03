# MacBox for 86Box

A community-maintained fork of [MacBox by Moonif](https://github.com/Moonif/MacBox), providing a macOS interface for managing virtual machines running in [86Box](https://github.com/86Box/86Box).

## Features

- Create, import and manage multiple virtual machines.
- Rename virtual machines and their underlying directories.
- Create independently named full virtual machine duplicates.
- Duplicate hardware configurations without copying virtual disks.
- Create virtual machines from built-in hardware templates.
- Save, reuse and manage custom virtual machine templates.
- Manage 86Box application, ROM and Assets updates through Version Manager.
- Check for and install authenticated MacBox application updates.
- Select a custom 86Box version for individual virtual machines.
- Safely relocate managed virtual machine storage.
- Recover interrupted virtual machine storage operations.

## Download

Download MacBox from the [settloe99/MacBox releases page](https://github.com/settloe99/MacBox/releases).

### Compatibility

- Universal application and self-update helper binaries for Intel (x86_64) and Apple Silicon (ARM64) Macs.
- Minimum supported operating system: macOS 12 Monterey.

Development and functional acceptance testing are performed on Apple Silicon. Native Intel hardware and all supported macOS versions have not been independently tested.

Versions of macOS earlier than Monterey are not supported.

### macOS security

MacBox is distributed with ad-hoc code signing. It is not signed with an Apple Developer ID certificate or notarised by Apple.

macOS may block the application when it is first opened. If you trust the download and choose to allow it, attempt to open MacBox, then visit **System Settings > Privacy & Security > Open Anyway**.

See [Apple's instructions](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac).

Do not disable Gatekeeper system-wide.

### Release authentication

Releases include:

- `MacBox-v<version>.zip`: the application package.
- `MacBox-release.manifest`: release version and SHA-256 checksum.
- `MacBox-release.manifest.sig`: cryptographic signature.

The maintained updater uses an embedded public key to authenticate release manifests and verify update packages. Ad-hoc code signing does not provide Apple-verified publisher identity.

## Original project

MacBox was originally created by [Moonif](https://github.com/Moonif/MacBox). This fork preserves the original project's attribution and licence.

See [LICENSE](LICENSE) for licence terms.

## MacBox 0.6.8

This release expands virtual machine management, making it easier to organise, duplicate and reuse virtual machine configurations.

### Virtual Machine Management

- Rename virtual machines through the context menu or details panel.
- Safely rename physical VM directories independently of their display names.
- Automatically rewrite supported internal media and shader references.
- Create full virtual machine duplicates with user-defined names.
- Preserve VM metadata and emulator preferences during duplication.
- Create configuration-only duplicates without copying virtual disks, attached media or saved machine state.

### Reusable Custom Templates

- Save existing virtual machine hardware configurations as reusable templates.
- Select custom templates alongside built-in templates when creating virtual machines.
- Preserve required shader resources independently of the original virtual machine.
- Automatically detach storage media and reset inherited machine identities.
- Manage custom templates and move unwanted templates to the Trash.
- Create multiple independent virtual machines from the same template.

### Reliability and Safety

- SHA-256 verification of copied virtual machine files and resources.
- Exclusive directory publication with destination collision protection.
- Atomic virtual machine registry updates.
- Automatic recovery of interrupted folder renaming, duplication and custom template creation operations.
- Protection against unsafe media dependencies and operations while virtual machines are running.
- Independent emulator UUIDs and network MAC addresses for newly created copies.
- Background copying and verification with an animated progress window.

### Testing and Limitations

VM renaming, directory renaming, full duplication, configuration-only duplication and custom template management have passed isolated Release-Test acceptance.

Transaction rollback, simulated interruption recovery and genuine registry write failures have been tested.

Full duplication rejects unsupported media dependencies, including differencing VHD images and external writable disks. Custom templates and configuration-only copies retain supported internal shader resources.

Interrupted duplication operations may retain recovery copies in hidden staging directories, which can consume additional disk space.

Both the production application and external self-update helper have been verified as universal binaries. Production release signatures and package integrity have also been verified.

Native Intel execution, physical power-loss recovery and all possible guest hardware and media configurations have not been independently tested.

## MacBox 0.6.7

### 86Box Assets Updater

- Added support for installing and updating 86Box Assets directly through Version Manager.
- Automatic detection of bundled and externally installed Assets.
- Secure transactional installation and revision tracking.
- Consistent circular download progress indicators.
- Automatic cleanup of completed Assets update transactions.

### Version Manager Improvements

- Added **Check for Updates…** to the MacBox application menu.
- Unified update checks for 86Box, ROMs, Assets and MacBox.
- Included Assets in the main application's update counter.
- Live synchronisation between Version Manager and the main window.
- Automatic status refresh following successful installations.
- Prevention of overlapping update checks.
- Deferred update checks during active installations.

### Network Reliability

- Improved handling of offline connections, timeouts and HTTP errors.
- Independent failure handling for individual update components.
- GitHub API rate-limit detection with retry deadline information.
- Automatic suppression of GitHub requests during active rate-limit restrictions.
- Persistent rate-limit tracking across application restarts.
- Conditional HTTP requests and ETag caching.
- Improved recovery following network interruptions.

### Security and Stability

- Preserved existing updater authentication, archive validation and transactional installation safeguards.
- Improved diagnostic logging throughout the update-check lifecycle.

## MacBox 0.6.6

The first community-driven improvement release of the
maintained MacBox fork.

### VM storage safety

Addresses Moonif/MacBox#31.

- Relocation restricted to registered managed VM directories.
- Unrelated files and directories remain untouched.
- Verified copying using SHA-256.
- Preservation of recognised external media references.
- Destination conflict protection.
- Transactional publication and rollback.
- Interrupted relocation recovery.
- Protection against relocation while 86Box is running.
- Persistent storage location selection.
- Safe return to previous storage locations.
- Retention of original VM data as recovery copies.
- Background copying and verification with an animated
  modal progress window.

### Virtual machine launch improvements

- Fixed opening VM settings while another 86Box instance
  is running, based on Moonif/MacBox#62.
- Confirmed normal VM startup and shutdown behaviour
  through repeated launch tests.
- Verified updated 86Box emulator code integrity.

### BIOS keyboard workaround

Investigation of Moonif/MacBox#56 confirmed identical
keyboard behaviour when launching 86Box independently
of MacBox.

On MacBooks without a dedicated numeric keypad, use:

- Fn + Up Arrow for Page Up.
- Fn + Down Arrow for Page Down.

These combinations can change BIOS settings where
supported by the emulated BIOS.

### Testing and limitations

Storage relocation, rollback, simulated interruption
recovery and return relocation were tested using an
isolated VM laboratory.

Original recovery copies consume additional disk space
and are not automatically deleted.

Live production storage relocation, uncommon media
dependencies, physical power-loss recovery and very
large virtual disk relocations have not been
independently verified.

Historical intermittent VM startup failures were not
reproduced during six successful launch tests.

The exact historical updater failure environment
reported in Moonif/MacBox#57 was not reproduced.

Credit to the original community reporters and
contributors whose work informed this release.

## MacBox 0.6.5

This release continues the maintenance of MacBox, originally
created by Moonif and now maintained by settloe99.

### Improvements

- Universal MacBox application and external updater helper,
  supporting Intel and Apple Silicon architectures.
- Automatic migration from the original Moonif MacBox installation.
- Preservation of existing virtual machines and missing legacy
  application preferences.
- Administrator-authorised updates for protected installations
  at `/Applications/MacBox.app`.
- Transactional application replacement with backup and rollback.
- Independent signed-release authentication and SHA-256 verification.
- Hardened ZIP archive validation.
- Improved experimental 86Box release descriptions.
- Correct numeric version comparisons and downgrade prevention.
- Release notes hidden when MacBox is up to date.
- Updated application attribution.

### Compatibility and distribution

The minimum deployment target remains macOS 12.0.

MacBox is distributed with ad-hoc code signing and independently
authenticated release packages. It is not Apple Developer ID
signed or notarised.

macOS may require initial approval through Privacy & Security.

### Validation

Production migration, application relaunch and VM preservation
have been tested on Apple Silicon.

Intel helper execution has been tested through Rosetta.
Native Intel hardware and all supported macOS versions have
not been independently tested.

Administrator-authorised migration, replacement and rollback
have passed isolated protected-installation tests. The complete
elevated production UI workflow has not been independently tested.
