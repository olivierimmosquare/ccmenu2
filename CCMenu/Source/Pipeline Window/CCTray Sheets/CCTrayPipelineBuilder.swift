/*
 *  Copyright (c) Erik Doernenburg and contributors
 *  Licensed under the Apache License, Version 2.0 (the "License"); you may
 *  not use these files except in compliance with the License.
 */

import Foundation
import os

class CCTrayPipelineBuilder: ObservableObject {

    @Published var name: String = ""
    var feedUrl: String = ""
    var projects: [CCTrayProject] = [] { didSet { setDefaultName() }}

    func setDefaultName() {
        // A custom display name only makes sense when a single project is selected;
        // with multiple projects each pipeline uses its project name.
        name = (projects.count == 1) ? projects[0].name : ""
    }

    var canMakePipelines: Bool {
        // We're not calling makePipelines, even though that would reduce some
        // duplication, because makePipelines interacts with the keychain.
        return (URL(string: feedUrl) != nil) && !projects.isEmpty
    }


    func makePipelines(credential: HTTPCredential?) -> [Pipeline] {
        guard var feedUrl = URL(string: feedUrl) else { return [] }
        feedUrl = Self.applyCredential(credential, toURL: feedUrl)
        return projects.map({ project in
            let displayName = (projects.count == 1 && !name.isEmpty) ? name : project.name
            let feed = PipelineFeed(type: .cctray, url: feedUrl, name: project.name)
            var p: Pipeline = Pipeline(name: displayName, feed: feed)
            p.status = PipelineStatus(activity: .sleeping)
            p.status.lastBuild = Build(result: .unknown)
            return p
        })
    }


    static func applyCredential(_ credential: HTTPCredential?, toURL url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        if let credential, !credential.isEmpty {
            components.user = credential.user
            if !credential.password.isEmpty {
                do {
                    let newUrl = components.url?.absoluteURL ?? url
                    try Keychain.standard.setPassword(credential.password, forURL: newUrl.absoluteString)
                } catch {
                    let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "application")
                    logger.error("Error when storing password in keychain: \(error.localizedDescription, privacy: .public)")
                }
            }
        } else {
            components.user = nil
        }
        let newUrl = components.url?.absoluteURL ?? url
        return newUrl
    }

}
