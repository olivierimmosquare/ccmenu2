/*
 *  Copyright (c) Erik Doernenburg and contributors
 *  Licensed under the Apache License, Version 2.0 (the "License"); you may
 *  not use these files except in compliance with the License.
 */

import Foundation
import Combine
import os


final class PipelineModel: ObservableObject {

    @Published var pipelines: [Pipeline] { didSet { updateSettings() } }
    @Published var cctrayRules: [CCTrayRule] = [] { didSet { saveCCTrayRulesToUserDefaults() } }
    @Published var lastStatusChange: StatusChange?
    private var timer: Timer? = nil

    init() {
        pipelines = []
    }

    func update(pipeline: Pipeline) {
        guard let idx = pipelines.firstIndex(where: { $0.id == pipeline.id }) else { return }
        let change = StatusChange(pipeline: pipeline, previousStatus: pipelines[idx].status)
        pipelines[idx] = pipeline
        pipelines[idx].lastUpdated = Date()
        if change.kind != .noChange {
            lastStatusChange = change
        }
        let buildingCount = pipelines.filter({ $0.status.activity == .building }).count
        if (buildingCount > 0) && (timer == nil) {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                self.objectWillChange.send()
            }
        }
        if (buildingCount == 0) && (timer != nil) {
            timer?.invalidate()
            timer = nil
        }
    }

    @discardableResult
    func add(pipeline newPipeline: Pipeline) -> Bool {
        if pipelines.contains(where: { $0.id == newPipeline.id }) {
            return false
        }
        pipelines.append(newPipeline)
        // Adding a project explicitly lifts its exclusion; otherwise, once the
        // project left the feed and came back, the rule would not add it again.
        if let projectName = newPipeline.feed.name {
            for i in cctrayRules.indices where cctrayRules[i].covers(newPipeline) && cctrayRules[i].excludedProjects.contains(projectName) {
                cctrayRules[i].excludedProjects.remove(projectName)
            }
        }
        return true
    }

    /// Removes a pipeline or a CCTray rule, whichever the id refers to.
    func remove(itemId: String) {
        if cctrayRules.contains(where: { $0.id == itemId }) {
            remove(cctrayRuleId: itemId)
        } else {
            remove(pipelineId: itemId)
        }
    }

    /// Removes a pipeline at the user's request. A pipeline that a CCTray rule
    /// keeps in sync is excluded from that rule, so the next sync doesn't add it again.
    func remove(pipelineId: String) {
        guard let idx = pipelines.firstIndex(where: { $0.id == pipelineId }) else { return }
        let pipeline = pipelines.remove(at: idx)
        guard let projectName = pipeline.feed.name else { return }
        for i in cctrayRules.indices where cctrayRules[i].covers(pipeline) {
            cctrayRules[i].excludedProjects.insert(projectName)
        }
    }

    @discardableResult
    func add(cctrayRule newRule: CCTrayRule) -> Bool {
        if cctrayRules.contains(where: { $0.id == newRule.id }) {
            return false
        }
        cctrayRules.append(newRule)
        return true
    }

    /// Removes the rule together with the pipelines it covers.
    func remove(cctrayRuleId: String) {
        guard let idx = cctrayRules.firstIndex(where: { $0.id == cctrayRuleId }) else { return }
        let rule = cctrayRules.remove(at: idx)
        pipelines.removeAll(where: { rule.covers($0) })
    }

    /// Brings the pipelines covered by the rules of a CCTray feed in line with
    /// the projects the feed lists: adds a pipeline for each new matching
    /// project that isn't excluded, removes those whose project is gone, and
    /// keeps them named without the shared prefix and sorted by repository.
    func syncCCTrayRules(feedUrl: URL, projectNames: [String]) {
        let rules = cctrayRules.filter({ $0.feedUrl == feedUrl })
        // An empty feed is far more likely a server that is restarting than a
        // server without projects; treating it as such would remove every pipeline.
        guard !rules.isEmpty, !projectNames.isEmpty else { return }
        let available = Set(projectNames)
        let sharedSegments = CCTrayRule.sharedLeadingSegments(inProjectNames: projectNames)
        let displayName = { (projectName: String) in
            CCTrayRule.displayName(ofProjectName: projectName, droppingLeadingSegments: sharedSegments)
        }
        let isCovered = { (p: Pipeline) in rules.contains(where: { $0.covers(p) }) }

        var newList = pipelines
        for rule in rules {
            newList.removeAll(where: { rule.covers($0) && !available.contains($0.feed.name ?? "") })
            for name in projectNames where rule.matches(projectName: name) && !rule.excludedProjects.contains(name) {
                let p = Pipeline.cctrayPipeline(name: displayName(name), feedUrl: feedUrl, projectName: name)
                if !newList.contains(where: { $0.id == p.id }) {
                    newList.append(p)
                }
            }
        }
        // Only a pipeline still named after its full project name is renamed;
        // a name the user chose is kept.
        for i in newList.indices where isCovered(newList[i]) && newList[i].name == newList[i].feed.name {
            newList[i].name = displayName(newList[i].name)
        }
        // The rule pipelines are sorted within the slots they occupy, which
        // leaves the user's arrangement of the other pipelines untouched.
        let slots = newList.indices.filter({ isCovered(newList[$0]) })
        let sorted = slots.map({ newList[$0] }).sorted(by: { $0.name.lowercased() < $1.name.lowercased() })
        for (slot, pipeline) in zip(slots, sorted) {
            newList[slot] = pipeline
        }
        // A single assignment, so that subscribers see one change and the new
        // pipelines are fetched in one request.
        if newList.map({ [$0.id, $0.name] }) != pipelines.map({ [$0.id, $0.name] }) {
            pipelines = newList
        }
    }

    private func updateSettings() {
        // TODO: this is called, too, every time the status gets updated...
        savePipelinesToUserDefaults()
    }


    func loadPipelinesFromUserDefaults() {
        if let references = UserDefaults.active.array(forKey: DefaultsKey.cctrayRuleList.rawValue) as? [[String : Any]] {
            cctrayRules = references.compactMap({ CCTrayRule(reference: $0) })
        }
        if let references = UserDefaults.active.array(forKey: DefaultsKey.pipelineList.rawValue) as? [[String : String]] {
            pipelines = references.compactMap({ Pipeline(reference: $0) })
        }
        else if let references = UserDefaults.active.array(forKey: "Projects") as? [[String : String]]  {
            pipelines = references.compactMap({ Pipeline(legacyReference: $0) })
        }
        else {
            let url = GitHubAPI.feedUrl(owner: "ccmenu", repository: "ccmenu2", workflow: "build-and-test.yaml", branch: "main")
            pipelines = [ Pipeline(name: "ccmenu2 | build-and-test", feed: PipelineFeed(type: .github, url: url)) ]
        }
    }

    private func savePipelinesToUserDefaults() {
        let references = pipelines.map({ $0.reference() })
        UserDefaults.active.set(references, forKey: DefaultsKey.pipelineList.rawValue)
    }

    private func saveCCTrayRulesToUserDefaults() {
        let references = cctrayRules.map({ $0.reference() })
        UserDefaults.active.set(references, forKey: DefaultsKey.cctrayRuleList.rawValue)
    }

    func loadPipelinesFromFile(_ filename: String) {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: filename))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            pipelines = try decoder.decode([Pipeline].self, from: data)
        } catch {
            fatalError("Couldn't load pipelines from \(filename): \(error)")
        }
    }

    func importPipelinesFromFile(url: URL) -> Error? {
        do {
            let document = try PipelineDocument(url: url)
            for (urlString, password) in document.passwords {
                do {
                    try Keychain.standard.setPassword(password, forURL: urlString)
                } catch {
                    let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "application")
                    logger.error("Error when storing imported password in keychain: \(error.localizedDescription, privacy: .public)")
                }
            }
            document.pipelines.forEach({ add(pipeline: $0) })
            return nil
        }
        catch {
            return error
        }
    }

    func exportPipelinesToDocument(selection: Set<String>, includePasswords: Bool = false) -> PipelineDocument {
        let pipelines = pipelinesForExport(selection: selection)
        return PipelineDocument(pipelines: pipelines, includePasswords: includePasswords)
    }

    func canExportPasswords(selection: Set<String>) -> Bool {
        pipelinesForExport(selection: selection).contains(where: { $0.feed.type == .cctray && $0.feed.url.user(percentEncoded: false) != nil })
    }

    private func pipelinesForExport(selection: Set<String>) -> [Pipeline] {
        selection.isEmpty ? pipelines : pipelines.filter({ selection.contains($0.id )})
    }

}


/// Follows one branch on every project of a CCTray feed, for feeds that name
/// their projects "<folder> » <repository> » <branch>" as Jenkins does. The
/// model keeps one pipeline per matching project, see `syncCCTrayRules`.
struct CCTrayRule: Identifiable, Hashable {

    static let separator = " » "

    /// Includes the user, exactly like the feed URL of the pipelines the rule
    /// creates; the password stays in the Keychain.
    var feedUrl: URL
    var branch: String
    /// Projects whose pipeline the user removed; the rule never adds them again.
    var excludedProjects: Set<String> = []

    // The prefix keeps rule ids apart from pipeline ids, which share the
    // selection of the pipeline list.
    var id: String {
        "rule|\(feedUrl.absoluteString)|\(branch)"
    }

    var pattern: String {
        "*\(Self.separator)\(branch)"
    }

    func matches(projectName: String) -> Bool {
        Self.branch(ofProjectName: projectName) == branch
    }

    func covers(_ pipeline: Pipeline) -> Bool {
        guard pipeline.feed.type == .cctray, pipeline.feed.url == feedUrl, let projectName = pipeline.feed.name else { return false }
        return matches(projectName: projectName)
    }

    static func branch(ofProjectName name: String) -> String? {
        guard let range = name.range(of: separator, options: .backwards) else { return nil }
        let branch = String(name[range.upperBound...])
        return branch.isEmpty ? nil : branch
    }

    /// The number of leading segments that all names share, such as the
    /// "immosquare" folder in "immosquare » <repository> » <branch>".
    static func sharedLeadingSegments(inProjectNames names: [String]) -> Int {
        let segmented = names.map({ $0.components(separatedBy: separator) })
        guard var shared = segmented.first else { return 0 }
        for segments in segmented.dropFirst() {
            shared = zip(shared, segments).prefix(while: { $0.0 == $0.1 }).map(\.0)
        }
        return shared.count
    }

    /// The project name without its shared leading segments. The repository
    /// and the branch always stay, even in a feed with a single repository.
    static func displayName(ofProjectName name: String, droppingLeadingSegments count: Int) -> String {
        let segments = name.components(separatedBy: separator)
        return segments.dropFirst(min(count, max(segments.count - 2, 0))).joined(separator: separator)
    }

    /// The branches worth offering as a rule: those present in at least two
    /// projects, such as main and develop, unlike feature branches.
    static func sharedBranches(inProjectNames names: [String]) -> [String] {
        var counts: [String: Int] = [:]
        names.compactMap({ branch(ofProjectName: $0) }).forEach({ counts[$0, default: 0] += 1 })
        return counts.filter({ $0.value >= 2 }).keys.sorted()
    }

}


extension CCTrayRule {

    init?(reference r: Dictionary<String, Any>) {
        guard
            let urlString = r["feedUrl"] as? String, let feedUrl = URL(string: urlString),
            let branch = r["branch"] as? String
        else {
            return nil
        }
        self.init(feedUrl: feedUrl, branch: branch, excludedProjects: Set(r["excludedProjects"] as? [String] ?? []))
    }

    func reference() -> Dictionary<String, Any> {
        [ "feedUrl": feedUrl.absoluteString,
          "branch": branch,
          "excludedProjects": excludedProjects.sorted(),
        ]
    }

}


extension Pipeline {

    static func cctrayPipeline(name: String, feedUrl: URL, projectName: String) -> Pipeline {
        var p = Pipeline(name: name, feed: PipelineFeed(type: .cctray, url: feedUrl, name: projectName))
        p.status = PipelineStatus(activity: .sleeping)
        p.status.lastBuild = Build(result: .unknown)
        return p
    }

}

