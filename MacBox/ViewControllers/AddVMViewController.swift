//
//  AddVMViewController.swift
//  MacBox
//
//  Created by Moonif on 4/10/23.
//

import Cocoa

class AddVMViewController: NSViewController {

    // IBOutlets
    @IBOutlet weak var vmNameTextField: NSTextField!
    @IBOutlet var vmDescriptionTextView: NSTextView!
    @IBOutlet weak var vmPathStatusTextField: NSTextField!
    @IBOutlet weak var vmTemplateComboBox: NSComboBox!
    @IBOutlet weak var vmSpecMachine: NSTextField!
    @IBOutlet weak var vmSpecCPU: NSTextField!
    @IBOutlet weak var vmSpecRAM: NSTextField!
    @IBOutlet weak var vmSpecHDD: NSTextField!
    @IBOutlet weak var vmSpecMachineLogo: NSImageView!
    @IBOutlet weak var vmTemplateShaderOption: NSButton!

    // Variables
    private let fileManager = FileManager.default
    var vmTemplateList: [VMTemplate] = []
    var currentVMTemplate: VMTemplate?

    let nameTextFieldMaxLimit: Int = 32

    // View did load
    override func viewDidLoad() {
        super.viewDidLoad()

        // Set delegates
        vmNameTextField.delegate = self
        vmTemplateComboBox.delegate = self
        vmTemplateComboBox.dataSource = self

        // Config views
        configView()

    }

    // View will appear
    override func viewWillAppear() {

        super.viewWillAppear()

        self.view.window?.styleMask.remove(.fullScreen)
        self.view.window?.styleMask.remove(.resizable)

        let previousSelection =
            vmTemplateComboBox.indexOfSelectedItem

        if previousSelection >= 0 {

            vmTemplateComboBox.deselectItem(
                at: previousSelection
            )
        }

        currentVMTemplate = nil

        populateVMTemplates()

        vmTemplateComboBox.selectItem(at: 0)

        vmTemplateShaderOption.isTransparent = true

        setVMSpecs(vmConfigPath: "")
    }

    // Config views initial properties
    private func configView() {
        // Specs text
        vmSpecMachine.stringValue = "-"
        vmSpecCPU.stringValue = "-"
        vmSpecRAM.stringValue = "-"
        vmSpecHDD.stringValue = "-"
        vmSpecMachineLogo.image = nil
        // Patch status text
        let homeDirPath = MainViewController.instance.homeDirURL.path
        vmPathStatusTextField.stringValue = String(format: NSLocalizedString("VM will be created at: \"%@\".", comment: ""), homeDirPath)
        // Shader option
        vmTemplateShaderOption.isTransparent = true
    }

    // Populate VM templates
    private func populateVMTemplates() {
        // Clear list
        vmTemplateList.removeAll()
        // Add default item
        vmTemplateList.append(VMTemplate())

        // Add VM templates paths
        var vmTemplateListSort: [VMTemplate] = []
        let vmTemplatesPaths = Bundle.main.paths(forResourcesOfType: nil, inDirectory: "Templates")
        for path in vmTemplatesPaths {
            // Create and add VM template
            var vmTemplate = VMTemplate()

            // Set template data paths
            vmTemplate.infoPath = path.appending("/macbox.inf")
            vmTemplate.configPath = path.appending("/86box.cfg")

            if fileManager.fileExists(atPath: vmTemplate.infoPath ?? "") {
                let ini = IniParser()

                let vmTemplateDescription = ini.parseConfig(vmTemplate.infoPath ?? "")["General"]?["Description"] ?? ""
                let vmTemplateYear = ini.parseConfig(vmTemplate.infoPath ?? "")["General"]?["Year"] ?? ""

                // VM template name
                vmTemplate.name = vmTemplateDescription
                // VM template year
                vmTemplate.year = vmTemplateYear
                // VM template logo
                if let machineLogo = ini.parseConfig(vmTemplate.infoPath ?? "")["General"]?["Logo"] {
                    vmTemplate.machineLogo = machineLogo
                }
            }

            vmTemplateListSort.append(vmTemplate)
        }
        // Add and sort VM templates list
        vmTemplateList.append(contentsOf: vmTemplateListSort.sorted(by: { $0.year ?? "" < $1.year ?? "" }))

        // Discover separately stored custom templates.

        do {

            let root =
                try VMStorageRelocationPlan
                    .customVMTemplateRoot()

            let customTemplates =
                try VMStorageRelocationPlan
                    .listCustomVMTemplates(
                        root: root
                    )

            for template in customTemplates {

                let directory =
                    VMStorageRelocationPlan
                        .customVMTemplateDirectory(

                            root: root,

                            id: template.id
                        )

                var entry = VMTemplate()

                entry.name = template.name

                entry.year = NSLocalizedString(
                    "Custom",
                    comment: ""
                )

                entry.machineLogo = template.machineLogo

                entry.configPath = directory
                    .appendingPathComponent("86box.cfg")
                    .path

                entry.customTemplateID = template.id

                entry.customDescription =
                    template.description

                vmTemplateList.append(entry)
            }

        } catch {

            let alert = NSAlert()

            alert.alertStyle = .warning

            alert.messageText =
                "Unable to load custom VM templates"

            alert.informativeText =
                error.localizedDescription

            alert.addButton(withTitle: "OK")

            alert.runModal()
        }

        // Reload combo box data
        vmTemplateComboBox.reloadData()
    }

    // Create VM
    private func createVM(name: String, description: String?, path: String?, logo: String?) -> VM {
        var vm = VM()

        // Set VM properties
        vm.name = name
        vm.description = description
        vm.path = path
        vm.logo = logo

        return vm
    }

    // Set current VM specs
    private func setVMSpecs(vmConfigPath: String) {
        if vmConfigPath != "" {
            // Parse config file and return string values
            let specsParser = SpecsParser()
            let parsedSpecs = specsParser.parseVMConfigFile(vmConfigPath: vmConfigPath)
            // Set specs strings
            vmSpecMachine.stringValue = parsedSpecs.machine
            vmSpecCPU.stringValue = parsedSpecs.cpu
            vmSpecRAM.stringValue = parsedSpecs.ram
            vmSpecHDD.stringValue = parsedSpecs.hdd

            // Define machine logo
            if let machineLogo = currentVMTemplate?.machineLogo {
                vmSpecMachineLogo.image = NSImage(named: machineLogo)
            }
            else {
                vmSpecMachineLogo.image = nil
            }
        }
        else {
            // Empty template selected
            vmSpecMachine.stringValue = "-"
            vmSpecCPU.stringValue = "-"
            vmSpecRAM.stringValue = "-"
            vmSpecHDD.stringValue = "-"
            vmSpecMachineLogo.image = nil
        }
    }

// ------------------------------------
// IBActions
// ------------------------------------

    // Add VM button action
    @IBAction func addVMButtonAction(_ sender: NSButton) {
        #if MACBOX_RELEASE_TEST

        // VM names are no longer restricted, but storage
        // must remain within the isolated Release-Test root.

        let expectedRoot = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(
                "MacBox-ReleaseTest",
                isDirectory: true
            ).standardizedFileURL

        guard MainViewController.instance.homeDirURL
                .standardizedFileURL.path == expectedRoot.path,
            expectedRoot.path ==
                expectedRoot.resolvingSymlinksInPath().path else {

            let alert = NSAlert()

            alert.alertStyle = .warning

            alert.messageText = "Release-Test VM restriction"

            alert.informativeText = """
            Test virtual machines can only be created
            within the isolated Release-Test directory.

            No virtual machine has been modified.
            """

            alert.addButton(withTitle: "OK")

            alert.runModal()

            return
        }

        #endif
        // Check if VM name was provided
        if vmNameTextField.stringValue.isEmpty {
            vmNameTextField.backgroundColor = .systemRed
            vmNameTextField.becomeFirstResponder()
            return
        }

        // Check if VM name was already taken
        for vmListEntry in MainViewController.instance.vmList {
            if vmNameTextField.stringValue == vmListEntry.name {
                // Show name taken alert
                let alert = NSAlert()

                alert.messageText = NSLocalizedString("VM name is already taken!", comment: "")
                alert.alertStyle = .critical
                alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))

                let _ = alert.runModal()

                return
            }
        }

        // Create a VM and add it to the table view
        var logo: String?
        if vmTemplateComboBox.indexOfSelectedItem > 0 {
            // Logo
            if let machineLogo = currentVMTemplate?.machineLogo {
                logo = machineLogo
            }
            // Shader
            if vmTemplateShaderOption.state == .on {
                currentVMTemplate?.useShader = true
            }
        }

        let description: String

        if currentVMTemplate?.isCustom == true,

        vmDescriptionTextView.string.isEmpty {

            description =
                currentVMTemplate?.customDescription ?? ""

        } else {

            description = vmDescriptionTextView.string
        }

        let vm = createVM(

            name: vmNameTextField.stringValue,

            description: description,

            path: nil,

            logo: logo
        )

        if let templateID =
            currentVMTemplate?.customTemplateID {

            do {

                try MainViewController.instance
                    .createVMFromCustomTemplate(

                        vm: vm,

                        templateID: templateID
                    )

            } catch {

                let alert = NSAlert()

                alert.alertStyle = .warning

                alert.messageText =
                    "Unable to create virtual machine"

                alert.informativeText =
                    error.localizedDescription

                alert.addButton(withTitle: "OK")

                alert.runModal()

                if MainViewController.instance
                    .vmManagementNeedsRecovery {

                    NSApp.terminate(nil)
                }

                return
            }

        } else {

            MainViewController.instance.addVM(

                vm: vm,

                vmTemplate: currentVMTemplate
            )
        }

        // Dismiss the add VM tabVC modal view
        if let tabVC = self.parent as? NSTabViewController {
            dismiss(tabVC)
        }
    }
}

// ------------------------------------
// TextField Delegate
// ------------------------------------
extension AddVMViewController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        if let textField = obj.object as? NSTextField {
            textField.backgroundColor = NSColor.textBackgroundColor
            if textField.stringValue.count > nameTextFieldMaxLimit {
                textField.stringValue = String(textField.stringValue.dropLast())
            }
        }
    }
}

// ------------------------------------
// VMTemplate ComboBox Delegate
// ------------------------------------
extension AddVMViewController: NSComboBoxDelegate, NSComboBoxDataSource {
    func numberOfItems(in comboBox: NSComboBox) -> Int {
        return vmTemplateList.count
    }

    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
        var vmDescription = ""
        if let vmYear = vmTemplateList[index].year {
            vmDescription.append("[\(vmYear)]")
        }
        if let vmName = vmTemplateList[index].name {
            vmDescription.append(" \(vmName)")
        }
        return vmDescription
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        if vmTemplateComboBox.indexOfSelectedItem >= 0 {
            // Set shader option
            if vmTemplateComboBox.indexOfSelectedItem > 0 {
                vmTemplateShaderOption.isTransparent = false
                vmTemplateShaderOption.state = .on
            }
            else {
                vmTemplateShaderOption.isTransparent = true
            }
            // Set current vm template
            let vmTemplate = vmTemplateList[vmTemplateComboBox.indexOfSelectedItem]
            currentVMTemplate = vmTemplateComboBox.indexOfSelectedItem == 0 ? nil : vmTemplate

            // Custom templates already contain their own
            // validated shader configuration and resources.

            if vmTemplate.isCustom {

                vmTemplateShaderOption.isTransparent = true

                vmTemplateShaderOption.state = .off
            }

            // Set current vm template specs
            setVMSpecs(vmConfigPath: vmTemplate.configPath ?? "")
        }
    }
}
