import CollabCore
import SwiftUI

struct ProjectsView: View {
    @Bindable var model: InboxModel
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            PopoverScrollBody(maxHeight: 388) {
                VStack(alignment: .leading, spacing: 0) {
                    if model.projects.isEmpty {
                        Text("尚未添加项目，点击下方按钮选择本地目录")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                            .padding(.horizontal, 16)
                    } else {
                        ForEach(Array(model.projects.enumerated()), id: \.element.id) { index, project in
                            projectRow(project)
                            if index < model.projects.count - 1 {
                                Divider()
                                    .padding(.leading, 12)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    model.actions.addProject()
                } label: {
                    Label("添加项目", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("返回好友列表")

            Text("项目")
                .font(.headline)

            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private func projectRow(_ project: Project) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(project.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            NativeSwitchToggle(
                isOn: Binding(
                    get: { project.exposed },
                    set: { model.actions.setProjectExposed(project.id, $0) }
                )
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

#Preview("项目列表") {
    MenuBarRoot(model: .preview, initialRoute: .projects)
}
