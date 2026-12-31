import Foundation

/// Reads what is actually on disk in Whisplet's own Models folder. Nothing is
/// downloaded and nothing is assumed present; a role with no matching file
/// reports `.missing`.
enum ModelInventory {
    static func scan(in directory: URL = AppPaths.models) -> [RuntimeModel] {
        let names: [(role: RuntimeModel.Role, displayName: String)] = [
            (.recogniser, "Parakeet TDT 0.6B v3"),
            (.cleanup, "S1-mini Q4_K_M"),
            (.summaries, "Gemma 4 E4B QAT Q4_0")
        ]
        return names.map { role, displayName in
            guard let match = (try? matches(for: role, in: directory))?.first else {
                return RuntimeModel(role: role, name: displayName, state: .missing, location: nil)
            }
            return RuntimeModel(role: role,
                                name: match.lastPathComponent,
                                state: .installed(bytes: size(of: match)),
                                location: match)
        }
    }

    /// Everything the runtime could load for a role, its own pick first. This
    /// follows `ModelLocations.resolve`: a recogniser is known by its contents,
    /// a text model by its name, in the folder itself or one level down.
    private static func matches(for role: RuntimeModel.Role, in directory: URL) throws -> [URL] {
        let manager = FileManager.default
        let children = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                       options: [.skipsHiddenFiles])
        if role == .recogniser {
            if missingPieces(in: directory).isEmpty { return [directory] }
            let complete = children.filter { missingPieces(in: $0).isEmpty }
            let exact = "parakeet-tdt-0.6b-v3"
            return complete.filter { $0.lastPathComponent == exact } + complete.filter { $0.lastPathComponent != exact }
        }
        return ([directory] + children)
            .flatMap { (try? manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles])) ?? [] }
            .filter { $0.pathExtension.lowercased() == "gguf" && $0.lastPathComponent.lowercased().contains(roleHint(role)) }
            .sorted { $0.path < $1.path }
    }

    /// The v3 pieces a folder lacks, by the names the pinned runtime loads. The
    /// compact variant uses the same names, so it gets no exception.
    private static func missingPieces(in folder: URL, eachHolding inner: String = "") -> [String] {
        func has(_ piece: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(piece).path
                                           + (piece.hasSuffix(".mlmodelc") ? inner : ""))
        }
        return ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
                "JointDecisionv3.mlmodelc", "parakeet_vocab.json"].filter { !has($0) }
    }

    /// What a recogniser folder holds, at any depth, that is not part of a
    /// recogniser: another role's model, or a link to files kept elsewhere.
    private static func foreignContents(of folder: URL) -> ImportProblem? {
        let walker = FileManager.default.enumerator(at: folder.resolvingSymlinksInPath(),
                                                    includingPropertiesForKeys: [.isSymbolicLinkKey])
        while let child = walker?.nextObject() as? URL {
            if child.pathExtension.lowercased() == "gguf" { return .containsTextModel }
            if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return .containsLinks }
        }
        return nil
    }

    /// A fragment of the file name that tells the two GGUF roles apart.
    static func roleHint(_ role: RuntimeModel.Role) -> String {
        switch role {
        case .recogniser: return "parakeet"
        // Must match the needle the runtime resolves with, or a file can look
        // installed here and missing to the loader.
        case .cleanup: return "s1-mini"
        case .summaries: return "gemma-4-e4b"
        }
    }

    /// Recursive size, so a Core ML directory reports something meaningful.
    static func size(of url: URL) -> Int64 {
        let url = url.resolvingSymlinksInPath()
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int64) as? Int64 ?? 0
        }
        var total: Int64 = 0
        if let walker = manager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let child as URL in walker {
                total += (try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0.map(Int64.init) } ?? 0
            }
        }
        return total
    }

    /// Checks a file or folder the user picked before Whisplet copies it in.
    /// This is a shape check, not a claim that the model is any good.
    static func validate(_ url: URL, for role: RuntimeModel.Role) -> Result<String, ImportProblem> {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .failure(.notFound)
        }
        switch role {
        case .recogniser:
            guard isDirectory.boolValue else { return .failure(.expectedFolder) }
            let missing = missingPieces(in: url, eachHolding: "/coremldata.bin")
            guard missing.isEmpty else { return .failure(.incompleteRecogniser(missing)) }
            // A copied link would still depend on files outside Whisplet, and a
            // copied text model would be tied to this folder's replacement.
            if let problem = foreignContents(of: url) { return .failure(problem) }
            return .success(url.lastPathComponent)
        case .cleanup, .summaries:
            guard !isDirectory.boolValue else { return .failure(.expectedFile) }
            guard url.pathExtension.lowercased() == "gguf" else { return .failure(.notGGUF) }
            if let other = otherRole(named: url, than: role) { return .failure(.belongsTo(other)) }
            guard size(of: url) > 1_000_000 else { return .failure(.tooSmall) }
            let handle = try? FileHandle(forReadingFrom: url)
            defer { try? handle?.close() }
            guard (try? handle?.read(upToCount: 4)) == Data("GGUF".utf8) else { return .failure(.notGGUF) }
            return .success(url.lastPathComponent)
        }
    }

    /// Copies a model into Whisplet's own folder, for imports and verified
    /// downloads alike. The source is only ever read. The copy is checked in a
    /// hidden folder and then swapped in as one step, so any failure leaves the
    /// installed model exactly as it was.
    static func install(_ url: URL, for role: RuntimeModel.Role, into directory: URL = AppPaths.models) throws {
        try operations.withLock {
            let manager = FileManager.default
            _ = try validate(url, for: role).get()
            let source = url.resolvingSymlinksInPath()
            guard !isInside(source, directory), !isInside(directory, source) else { throw ImportProblem.insideModels }
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)

            // Name the copy so it is visible and the roles can be told apart.
            var name = String(url.lastPathComponent.drop { $0 == "." })
            if !name.lowercased().contains(roleHint(role)) { name = "\(roleHint(role))-\(name)" }

            let installed = try ownedItem(for: role, in: directory)
            let staging = try emptyStaging(for: role, in: directory)
            defer { try? manager.removeItem(at: staging) }
            let copy = staging.appendingPathComponent(name)
            try manager.copyItem(at: source, to: copy)
            _ = try validate(copy, for: role).get()

            let target = (installed?.deletingLastPathComponent() ?? directory).appendingPathComponent(name)
            guard let current = installed ?? (manager.fileExists(atPath: target.path) ? target : nil) else {
                return try move(copy, to: target, RENAME_EXCL)
            }
            // With nothing usable installed, only a broken earlier copy of the same
            // import may be replaced: a real folder holding nothing this one lacks.
            if installed == nil {
                guard try manager.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType == .typeDirectory,
                      foreignContents(of: target) == nil,
                      Set(try manager.subpathsOfDirectory(atPath: target.path).filter { !$0.hasSuffix(".DS_Store") })
                        .isSubset(of: try manager.subpathsOfDirectory(atPath: copy.path))
                else { throw ImportProblem.unclearCopy(role) }
            }
            try move(copy, to: current, RENAME_SWAP)
            // The new model is live. If its own name is taken it keeps the old one.
            if current.lastPathComponent != name { try? move(current, to: target, RENAME_EXCL) }
        }
    }

    /// Deletes Whisplet's own copy for a role, after the user confirms. It
    /// refuses when it cannot tell exactly which item that is.
    static func remove(_ role: RuntimeModel.Role, from directory: URL = AppPaths.models) throws {
        try operations.withLock {
            guard let item = try ownedItem(for: role, in: directory) else { throw ImportProblem.notFound }
            // Out of sight in one step, so a failed delete never leaves half a model.
            let staging = try emptyStaging(for: role, in: directory)
            try move(item, to: staging.appendingPathComponent(item.lastPathComponent), RENAME_EXCL)
            try FileManager.default.removeItem(at: staging)
        }
    }

    /// One change to the Models folder at a time.
    private static let operations = NSLock()

    /// The single item a role may replace or remove; nil when there is none.
    private static func ownedItem(for role: RuntimeModel.Role, in directory: URL) throws -> URL? {
        let found = try matches(for: role, in: directory)
        guard let item = found.first else { return nil }
        guard found.count == 1, otherRole(named: item, than: role) == nil,
              isInside(item.deletingLastPathComponent(), directory) else { throw ImportProblem.unclearCopy(role) }
        // The whole item goes, so it must hold nothing else: no other model or
        // link in a recogniser, and a text model is never a folder.
        var isDirectory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory)
        guard role == .recogniser ? foreignContents(of: item) == nil : !isDirectory.boolValue else {
            throw ImportProblem.unclearCopy(role)
        }
        return item
    }

    /// The other text model a file name also claims to be, if any.
    private static func otherRole(named url: URL, than role: RuntimeModel.Role) -> RuntimeModel.Role? {
        guard role != .recogniser else { return nil }
        let other: RuntimeModel.Role = role == .cleanup ? .summaries : .cleanup
        return url.lastPathComponent.lowercased().contains(roleHint(other)) ? other : nil
    }

    private static func isInside(_ url: URL, _ folder: URL) -> Bool {
        func parts(_ url: URL) -> [Substring] { url.resolvingSymlinksInPath().path.lowercased().split(separator: "/") }
        return parts(url).starts(with: parts(folder))
    }

    /// Hidden, so neither `scan` nor the runtime sees it, and on the same volume
    /// so moves are atomic. Clears what an interrupted earlier attempt left.
    private static func emptyStaging(for role: RuntimeModel.Role, in directory: URL) throws -> URL {
        let staging = directory.appendingPathComponent(".whisplet-import-\(role.rawValue)", isDirectory: true)
        if FileManager.default.fileExists(atPath: staging.path) { try FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        return staging
    }

    private static func move(_ source: URL, to target: URL, _ flag: Int32) throws {
        guard renamex_np(source.path, target.path, UInt32(flag)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    enum ImportProblem: LocalizedError, Equatable {
        case notFound, expectedFolder, expectedFile, notGGUF, tooSmall, containsLinks, containsTextModel, insideModels
        case incompleteRecogniser([String])
        case belongsTo(RuntimeModel.Role), unclearCopy(RuntimeModel.Role)

        var errorDescription: String? {
            switch self {
            case .notFound: return "That file is no longer there."
            case .expectedFolder: return "The recogniser is a folder of Core ML models, not a single file."
            case .expectedFile: return "Pick the .gguf file itself, not the folder around it."
            case .incompleteRecogniser(let missing):
                return "That folder is not a complete Parakeet v3 recogniser. Missing or incomplete: \(missing.joined(separator: ", "))."
            case .containsLinks: return "That folder holds links to files kept elsewhere. Choose one with the real files inside."
            case .containsTextModel: return "That folder also holds a .gguf text model. Choose one with only the recogniser inside."
            case .insideModels: return "Choose a model kept outside Whisplet's own Models folder."
            case .belongsTo(let role): return "That file is named as the \(role.title.lowercased()) model."
            case .unclearCopy(let role):
                return "Whisplet cannot tell which \(role.title.lowercased()) model in its Models folder is its own copy. Show the folder in Finder, keep one, then try again."
            case .notGGUF: return "Text models need to be real .gguf files."
            case .tooSmall: return "That file is too small to be a model."
            }
        }
    }
}
