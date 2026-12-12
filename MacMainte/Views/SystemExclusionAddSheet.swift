import AppKit
import SwiftUI

/// 追加する前の1件。チェックの入った種類の除外に追加する
struct PendingSystemExclusion: Identifiable, Equatable {
    var path: String
    var isDirectory: Bool
    var spotlight: Bool
    var timeMachine: Bool

    var id: String { path }

    /// 同じパスは重ねない。すでに入っている種類は、最初からチェックを外しておく
    static func append(_ urls: [URL], to items: inout [PendingSystemExclusion], existing: [SystemExclusionEntry]) {
        let registered = Set(existing.map(\.id))
        for url in urls {
            let path = url.standardizedFileURL.path
            guard !items.contains(where: { $0.path == path }) else { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            items.append(PendingSystemExclusion(
                path: path,
                isDirectory: isDirectory.boolValue,
                // システム設定の Spotlight の除外に入れられるのはフォルダ（とディスク）だけ
                spotlight: isDirectory.boolValue && !registered.contains(SystemExclusionEntry.id(kind: .spotlight, path: path)),
                timeMachine: !registered.contains(SystemExclusionEntry.id(kind: .timeMachine, path: path))
            ))
        }
    }
}

/// ファイルやフォルダをまとめて、システム設定の除外に追加するシート
struct SystemExclusionAddSheet: View {
    let model: AppModel
    @Binding var items: [PendingSystemExclusion]
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("システム設定の除外に追加")
                .font(.headline)
            Text("ファイルやフォルダをここにドラッグするか、「選ぶ…」で足してください。システム設定から入れたのと同じ除外になり、このアプリの後始末（すべて外す）を使っても残ります。Spotlight に入れられるのはフォルダだけです。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("まとめて:")
                Toggle("Spotlight", sources: spotlightBindings, isOn: \.spotlight)
                    .disabled(spotlightBindings.isEmpty)
                Toggle("Time Machine", sources: timeMachineBindings, isOn: \.timeMachine)
                    .disabled(timeMachineBindings.isEmpty)
                Spacer()
                Button("選ぶ…", action: chooseItems)
            }
            itemTable
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) {
                    items = []
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(checkedCount == 0 ? "追加" : "\(checkedCount) 件を追加", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(checkedCount == 0 || model.isCleaningUp)
            }
        }
        .padding()
        .frame(width: 680, height: 460)
        .dropDestination(for: URL.self) { urls, _ in
            PendingSystemExclusion.append(urls, to: &items, existing: model.systemExclusions)
            return !urls.isEmpty
        } isTargeted: { isDropTargeted = $0 }
    }

    private var itemTable: some View {
        Table(items) {
            TableColumn("パス") { item in
                Label {
                    Text(item.path.abbreviatedPath)
                        .help(item.path)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: item.isDirectory ? "folder" : "doc")
                }
            }
            TableColumn("Spotlight") { item in
                kindCell(item, kind: .spotlight, isAvailable: item.isDirectory, isOn: binding(item.id, \.spotlight))
            }
            .width(90)
            TableColumn("Time Machine") { item in
                kindCell(item, kind: .timeMachine, isAvailable: true, isOn: binding(item.id, \.timeMachine))
            }
            .width(100)
            TableColumn("") { item in
                Button {
                    items.removeAll { $0.id == item.id }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("この一覧から外す")
            }
            .width(24)
        }
        .overlay {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.largeTitle)
                    Text("ここにファイルやフォルダをドラッグ")
                }
                .foregroundStyle(.secondary)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor, lineWidth: 3)
                .opacity(isDropTargeted ? 1 : 0)
        }
    }

    @ViewBuilder
    private func kindCell(_ item: PendingSystemExclusion, kind: SystemExclusionEntry.Kind, isAvailable: Bool, isOn: Binding<Bool>) -> some View {
        if registeredIDs.contains(SystemExclusionEntry.id(kind: kind, path: item.path)) {
            Text("登録済み")
                .foregroundStyle(.secondary)
        } else if !isAvailable {
            Text("フォルダのみ")
                .foregroundStyle(.secondary)
        } else {
            Toggle(kind.label, isOn: isOn)
                .labelsHidden()
        }
    }

    private var registeredIDs: Set<String> {
        Set(model.systemExclusions.map(\.id))
    }

    /// まとめて切り替えるときは、チェックボックスを出している行だけを対象にする
    private var spotlightBindings: [Binding<PendingSystemExclusion>] {
        let registeredIDs = registeredIDs
        return $items.filter { item in
            item.wrappedValue.isDirectory && !registeredIDs.contains(SystemExclusionEntry.id(kind: .spotlight, path: item.wrappedValue.path))
        }
    }

    private var timeMachineBindings: [Binding<PendingSystemExclusion>] {
        let registeredIDs = registeredIDs
        return $items.filter { item in
            !registeredIDs.contains(SystemExclusionEntry.id(kind: .timeMachine, path: item.wrappedValue.path))
        }
    }

    private var checkedCount: Int {
        items.filter { $0.spotlight || $0.timeMachine }.count
    }

    /// Table の行は値で渡されるので、チェックボックス用に id から元の行を書き換える Binding を作る
    private func binding(_ id: PendingSystemExclusion.ID, _ keyPath: WritableKeyPath<PendingSystemExclusion, Bool>) -> Binding<Bool> {
        Binding(
            get: { items.first { $0.id == id }?[keyPath: keyPath] ?? false },
            set: { newValue in
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index][keyPath: keyPath] = newValue
                }
            }
        )
    }

    private func chooseItems() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "選ぶ"
        panel.message = "システム設定の除外に追加するファイルやフォルダを選んでください"
        guard panel.runModal() == .OK else { return }
        PendingSystemExclusion.append(panel.urls, to: &items, existing: model.systemExclusions)
    }

    private func add() {
        let spotlightPaths = items.filter(\.spotlight).map(\.path)
        let timeMachinePaths = items.filter(\.timeMachine).map(\.path)
        items = []
        dismiss()
        Task { await model.addSystemExclusions(spotlightPaths: spotlightPaths, timeMachinePaths: timeMachinePaths) }
    }
}
