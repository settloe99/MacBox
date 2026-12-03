//
//  VMTemplate.swift
//  MacBox
//
//  Created by Moonif on 4/20/23.
//

import Foundation

struct VMTemplate {

    var name: String?

    var year: String?

    var infoPath: String?

    var configPath: String?

    var machineLogo: String?

    var useShader: Bool = false

    // Custom template metadata.

    var customTemplateID: UUID?

    var customDescription: String?

    var isCustom: Bool {

        customTemplateID != nil
    }
}