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
    /// All projects of the feed, which the selected rule entries are matched against.
    var availableProjectNames: [String] = []

    func setDefaultName() {
        // A custom display name only makes sense when a single project is selected;
        // with multiple projects, or a rule, each pipeline uses its project name.
        name = (projects.count == 1 && projects[0].ruleBranch == nil) ? projects[0].name : ""
    }

    var canMakePipelines: Bool {
        // We're not calling makePipelines, even though that would reduce some
        // duplication, because makePipelines interacts with the keychain.
        return (URL(string: feedUrl) != nil) && !projects.isEmpty
    }


    func makePipelines(credential: HTTPCredential?) -> [Pipeline] {
        makePipelinesAndRules(credential: credential).pipelines
    }

    /// Each selected rule entry yields a rule and, right away, the pipelines of
    /// the projects it matches; the model adds later ones as they appear.
    func makePipelinesAndRules(credential: HTTPCredential?) -> (pipelines: [Pipeline], rules: [CCTrayRule]) {
        guard var feedUrl = URL(string: feedUrl) else { return ([], []) }
        feedUrl = Self.applyCredential(credential, toURL: feedUrl)
        var pipelines: [Pipeline] = []
        var rules: [CCTrayRule] = []
        let sharedSegments = CCTrayRule.sharedLeadingSegments(inProjectNames: availableProjectNames)
        for project in projects {
            if let branch = project.ruleBranch {
                let rule = CCTrayRule(feedUrl: feedUrl, branch: branch)
                rules.append(rule)
                pipelines += availableProjectNames
                    .filter({ rule.matches(projectName: $0) })
                    .map({ name in
                        let displayName = CCTrayRule.displayName(ofProjectName: name, droppingLeadingSegments: sharedSegments)
                        return Pipeline.cctrayPipeline(name: displayName, feedUrl: feedUrl, projectName: name)
                    })
            } else {
                let displayName = (projects.count == 1 && !name.isEmpty) ? name : project.name
                pipelines.append(Pipeline.cctrayPipeline(name: displayName, feedUrl: feedUrl, projectName: project.name))
            }
        }
        var seenIds = Set<String>()
        pipelines = pipelines.filter({ seenIds.insert($0.id).inserted })
        return (pipelines, rules)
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
