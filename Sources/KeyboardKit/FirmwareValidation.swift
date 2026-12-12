extension KeyboardTemplate {
    package func validateMapping(_ mapping: FirmwareMapping, mappings: [FirmwareMapping] = [],
                                 socdPairs: [SOCDPair] = []) throws {
        guard capabilities.firmwareKeymap else { throw DeviceError.unsupported("firmware keymap") }
        try validateLayer(mapping.layer)
        try validateKey(mapping.keyID)
        switch mapping.action {
        case .restoreDefault, .transparent, .disabled: break
        case let .key(usage), let .consumer(usage):
            guard usage != 0 else { throw DeviceError.invalidArgument("empty key action") }
        case let .layerSwitch(_, target):
            try validateLayer(.layer(target))
        case let .modTap(tap, hold, term):
            try requireMode(.modTap)
            guard tap != 0, hold != 0, term > 0 else { throw DeviceError.invalidArgument("mod-tap") }
        case .dks:
            try requireMode(.dks)
        case let .toggle(usage):
            try requireMode(.toggle)
            guard usage != 0 else { throw DeviceError.invalidArgument("toggle") }
        case let .rapidSelect(partner):
            try requireMode(.rapidSelect)
            try validateKey(partner)
            guard partner != mapping.keyID else { throw DeviceError.invalidArgument("rapid select partner") }
        case .socd:
            var proposed = mappings.filter { $0.layer != mapping.layer || $0.keyID != mapping.keyID }
            proposed.append(mapping)
            try validateSOCDConfiguration(socdPairs, mappings: proposed)
        case let .macro(id, _):
            try requireMode(.macro)
            guard !id.isEmpty else { throw DeviceError.invalidArgument("macro ID") }
        }
    }

    package func validateSOCDConfiguration(_ pairs: [SOCDPair], mappings: [FirmwareMapping] = []) throws {
        try requireMode(.socd)
        guard Set(pairs.map(\.id)).count == pairs.count, pairs.allSatisfy({ !$0.id.isEmpty }) else {
            throw DeviceError.invalidArgument("empty or duplicate SOCD pair ID")
        }
        // A pair can also be bound from either endpoint. Count equivalent bindings only once.
        var combined = pairs
        for mapping in mappings {
            guard case let .socd(config) = mapping.action else { continue }
            let a = mapping.keyID, b = config.partnerKeyID
            if combined.contains(where: {
                $0.layer == mapping.layer && $0.resolution == config.resolution &&
                    (($0.keyA == a && $0.keyB == b) || ($0.keyA == b && $0.keyB == a))
            }) { continue }
            combined.append(.init(id: a, keyA: a, keyB: b, resolution: config.resolution, layer: mapping.layer))
        }
        guard combined.count <= (advancedKeys?.maxSOCDPairs ?? .max) else {
            throw DeviceError.invalidArgument("SOCD pair limit")
        }
        for pair in combined {
            try validateLayer(pair.layer)
            try validateKey(pair.keyA)
            try validateKey(pair.keyB)
        }
        if let issue = validateSOCDPairs(combined).first { throw DeviceError.invalidArgument(issue) }
    }

    package func validateMacros(_ macros: [MacroDefinition]) throws {
        try requireMode(.macro)
        guard macros.count <= (advancedKeys?.maxMacros ?? .max),
              Set(macros.map(\.id)).count == macros.count,
              macros.allSatisfy({ !$0.id.isEmpty && $0.steps.count <= (advancedKeys?.maxMacroSteps ?? .max) }) else {
            throw DeviceError.invalidArgument("macro ID, count or step limit")
        }
    }

    private func requireMode(_ mode: AdvancedKeyMode) throws {
        guard capabilities.firmwareKeymap, advancedKeys?.supportedModes.contains(mode) == true else {
            throw DeviceError.unsupported(mode.rawValue)
        }
    }

    private func validateLayer(_ layer: KeyLayer) throws {
        guard firmwareLayers?.contains(where: { $0.index == layer.index }) ?? (layer == .base || layer == .fn) else {
            throw DeviceError.invalidArgument("firmware layer")
        }
    }

    private func validateKey(_ id: String) throws {
        guard layout.keys.contains(where: { $0.id == id && !$0.fnReserved && ($0.fwCode != nil || $0.matrix != nil) }) else {
            throw DeviceError.invalidArgument("unknown or reserved key")
        }
    }
}
