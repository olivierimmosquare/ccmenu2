/*
 *  Copyright (c) Erik Doernenburg and contributors
 *  Licensed under the Apache License, Version 2.0 (the "License"); you may
 *  not use these files except in compliance with the License.
 */

import SwiftUI

struct AddCCTrayPipelineSheet: View {
    @Binding var config: PipelineSheetConfig
    @Environment(\.presentationMode) @Binding var presentation
    @State var useBasicAuth = false
    @State var credential = HTTPCredential(user: "", password: "")
    @StateObject private var projectList = CCTrayProjectList()
    @StateObject private var builder = CCTrayPipelineBuilder()

    var body: some View {
        VStack {
            Text("Add project from CCTray feed")
                .font(.headline)
                .padding(.bottom)
            Text("Enter the URL of a CCTray feed and retrieve the project list. If you receive an error message try opening the URL in a web browser. If the browser doesn't show an XML document in [cctray format](https://cctray.org/v1/) then the feed URL is incorrect.")
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom)

            CCTrayAuthView(useBasicAuth: $useBasicAuth, credential: $credential)
            .padding(.bottom)

            Form {
                HStack {
                    TextField("Server:", text: $builder.feedUrl, prompt: Text("URL"))
                        .accessibilityIdentifier("Server URL field")
                        .autocorrectionDisabled(true)
                        .onSubmit {
                            updateProjects()
                        }
                    Button("Get projects", systemImage: "arrow.down.circle") {
                        updateProjects()
                    }
                    .accessibilityIdentifier("Get projects button")
                    .disabled(builder.feedUrl.isEmpty)
                }

                LabeledContent("Projects:") {
                    List(projectList.items, selection: $projectList.selectionIds) { p in
                        if p.ruleBranch != nil {
                            HStack {
                                Text(p.name)
                                Spacer()
                                Text("all projects, kept in sync")
                                    .foregroundStyle(.secondary)
                            }
                            .help("Adds every project on this branch, and later the projects that appear on it in the feed.")
                        } else {
                            Text(p.name)
                        }
                    }
                    .frame(height: 120)
                    .border(.separator)
                }
                .accessibilityIdentifier("Project list")
                .onChange(of: projectList.selectionIds) {
                    builder.projects = projectList.selectedProjects
                }
                .padding(.bottom)

                HStack {
                    TextField("Display name:", text: $builder.name)
                        .accessibilityIdentifier("Display name field")
                    Button("Reset", systemImage: "arrowshape.turn.up.backward") {
                        builder.setDefaultName()
                    }
                }
                .disabled(projectList.selectedProjects.count > 1 || projectList.selectedProjects.contains(where: { $0.ruleBranch != nil }))
                .padding(.bottom)
            }

            HStack {
                Button("Cancel") {
                    presentation.dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    builder.availableProjectNames = projectList.projectNames
                    let result = builder.makePipelinesAndRules(credential: credentialOptional)
                    config.setPipelines(result.pipelines)
                    config.cctrayRules = result.rules
                    presentation.dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!builder.canMakePipelines)
            }
        }
        .frame(minWidth: 400)
        .frame(idealWidth: 450)
        .padding()
    }

    private func updateProjects() {
        guard !builder.feedUrl.isEmpty else { return }
        Task { await projectList.updateProjects(url: $builder.feedUrl, credential: credentialOptional) }
    }

    private var credentialOptional: HTTPCredential? {
        (useBasicAuth && !credential.isEmpty) ? credential : nil
    }
    
}


struct AddCCTrayPipelineSheet_Previews: PreviewProvider {
    static var previews: some View {
        Group {
//            AddCCTrayPipelineSheet(model: PipelineModel())
        }
    }
}

