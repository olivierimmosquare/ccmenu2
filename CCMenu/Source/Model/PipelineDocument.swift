/*
 *  Copyright (c) Erik Doernenburg and contributors
 *  Licensed under the Apache License, Version 2.0 (the "License"); you may
 *  not use these files except in compliance with the License.
 */

import SwiftUI
import UniformTypeIdentifiers

struct PipelineDocument: FileDocument {
    static var readableContentTypes: [UTType] = [ .json ]
    
    private(set) var pipelines: [Pipeline] = []
    // Passwords for CCTray feeds found in an imported file, keyed by feed URL.
    // The keychain is not touched here; the caller decides what to do with them.
    private(set) var passwords: [String: String] = [:]
    private var includePasswords = false

    init(pipelines: [Pipeline], includePasswords: Bool = false) {
        self.pipelines = pipelines
        self.includePasswords = includePasswords
    }

    init(url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
        defer { url.stopAccessingSecurityScopedResource() }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        let references = try decoder.decode([[String : String]].self, from: data)
        pipelines = references.compactMap({ Pipeline(reference: $0) })
        for r in references {
            if let url = r["feedUrl"], let password = r["password"], !password.isEmpty {
                passwords[url] = password
            }
        }
    }
    
    init(configuration: ReadConfiguration) throws {
        // can't use this because it seems impossible to create a ReadConfiguration
    }
    
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        var references = pipelines.map({ $0.reference() })
        if includePasswords {
            for (idx, pipeline) in pipelines.enumerated() {
                guard pipeline.feed.type == .cctray else { continue }
                if let password = ((try? Keychain.standard.getPassword(forURL: pipeline.feed.url)) ?? nil) {
                    references[idx]["password"] = password
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(references)
        let wrapper = FileWrapper(regularFileWithContents: data)
        return wrapper
    }
    
}
