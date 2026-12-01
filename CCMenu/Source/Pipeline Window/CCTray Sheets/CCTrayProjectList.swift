/*
 *  Copyright (c) Erik Doernenburg and contributors
 *  Licensed under the Apache License, Version 2.0 (the "License"); you may
 *  not use these files except in compliance with the License.
 */

import SwiftUI
import SecurityInterface

@MainActor
class CCTrayProjectList: ObservableObject {
    // Preselects the first project, never a rule entry, which would add every
    // project of a branch to someone who only wanted one.
    @Published private(set) var items = [CCTrayProject()] { didSet { selectionIds = firstProject.map({ [$0.id] }) ?? [] }}
    @Published var selectionIds = Set<Int>()
    var invalidServerTrust: SecTrust?

    var selectedProjects: [CCTrayProject] {
        items.filter({ selectionIds.contains($0.id) && $0.isValid })
    }

    /// The names of the projects in the feed, without the rule entries.
    var projectNames: [String] {
        items.filter({ $0.isValid && $0.ruleBranch == nil }).map(\.name)
    }

    private var firstProject: CCTrayProject? {
        items.first(where: { $0.isValid && $0.ruleBranch == nil })
    }

    func updateProjects(url urlBinding: Binding<String>, credential: HTTPCredential?) async {
        addSchemeIfNecessary(url: urlBinding)
        guard let baseUrl = URL(string: urlBinding.wrappedValue) else {
            items = [CCTrayProject(message: "The URL is invalid.")]
            return
        }
        items = [CCTrayProject(message: "updating")]
        let (actualURL, newItems) = await fetchProjects(urlList: makeUrlList(baseUrl: baseUrl), credential: credential)
        urlBinding.wrappedValue = actualURL.absoluteString
        items = newItems

        if let trust = invalidServerTrust {
            invalidServerTrust = nil
            if TrustManager.showCertificateTrustPanel(forTrust: trust) {
                await updateProjects(url: urlBinding, credential: credential)
            }
        }
    }

    private func addSchemeIfNecessary(url urlBinding: Binding<String>) {
        let userInput = urlBinding.wrappedValue
        if !userInput.hasPrefix("http://") && !userInput.hasPrefix("https://") {
            urlBinding.wrappedValue = "http://" + userInput
        }
    }

    private func makeUrlList(baseUrl: URL) -> [URL] {
        var list = [baseUrl]
        if baseUrl.pathExtension.isEmpty {
            let paths = ["/cctray.xml", "/dashboard/cctray.xml", "/go/cctray.xml", "/cc.xml", "/hudson/cc.xml", "/xml", "/XmlStatusReport.aspx", "/ccnet/XmlStatusReport.aspx"]
            list += paths.map({ var u = baseUrl; u.append(path: $0); return u })
        }
        return list
    }

    private func fetchProjects(urlList: [URL], credential: HTTPCredential?) async -> (URL, [CCTrayProject]) {
        var firstResponse: [CCTrayProject]? = nil
        for url in urlList {
            let projects: [CCTrayProject]
            do {
                let request = CCTrayAPI.requestForProjects(url: url, credential: credential)
                projects = try await fetchProjects(request: request)
            } catch {
                invalidServerTrust = TrustManager.includedSSLPeerTrust(forError: error)
                return (url, [CCTrayProject(message: error.localizedDescription)])
            }
            if projects.count == 0 {
                return (url, [CCTrayProject()])
            } else if projects[0].isValid {
                return (url, projects)
            }
            if firstResponse == nil {
                firstResponse = projects
            }
        }
        // firstResponse can't be empty at this point
        return (urlList[0], firstResponse!)
    }

    func fetchProjects(request: URLRequest) async throws -> [CCTrayProject] {
        let (data, response) = try await URLSession.feedSession.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.unsupportedURL) }
        if response.statusCode != 200 {
            return [CCTrayProject(message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode))]
        }
        let parser = CCTrayResponseParser()
        do {
            try parser.parseResponse(data)
        } catch {
            return [CCTrayProject(message: "The feed is not a valid XML document.")]
        }
        var list = parser.projectList.compactMap({ $0["name"] }).map({ CCTrayProject(name: $0) })
        list.sort(by: { r1, r2 in r1.name.lowercased().compare(r2.name.lowercased()) == .orderedAscending })
        let rules = CCTrayRule.sharedBranches(inProjectNames: list.map(\.name)).map({ CCTrayProject(ruleBranch: $0) })
        return rules + list
    }

}
