import Foundation
import Observation
import SwiftUI

struct PocketFavoriteFolder: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var seriesIDs: Set<String>
}

@MainActor
@Observable
final class PocketFavoritesModel {
    private(set) var folders: [PocketFavoriteFolder] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var storageKey: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func activate(_ scope: PocketProgressScope?) {
        guard let scope else {
            storageKey = nil
            folders = []
            return
        }
        let key = Self.key(for: scope)
        guard storageKey != key else { return }
        if let stored = defaults.object(forKey: key) {
            guard let data = stored as? Data,
                  let saved = try? JSONDecoder().decode([PocketFavoriteFolder].self, from: data) else {
                storageKey = nil
                folders = []
                return
            }
            folders = saved
        } else {
            folders = []
        }
        storageKey = key
    }

    @discardableResult
    func create(name: String, including seriesID: String? = nil) -> Bool {
        let proposed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canUse(proposed) else { return false }
        let folder = PocketFavoriteFolder(id: UUID(), name: proposed, seriesIDs: Set(seriesID.map { [$0] } ?? []))
        return save(folders + [folder])
    }

    @discardableResult
    func rename(_ id: UUID, to name: String) -> Bool {
        let proposed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canUse(proposed, except: id), let index = folders.firstIndex(where: { $0.id == id }) else { return false }
        var updated = folders
        updated[index].name = proposed
        return save(updated)
    }

    func toggle(seriesID: String, in id: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var updated = folders
        if !updated[index].seriesIDs.insert(seriesID).inserted {
            updated[index].seriesIDs.remove(seriesID)
        }
        save(updated)
    }

    func remove(_ id: UUID) {
        save(folders.filter { $0.id != id })
    }

    static func removeAccount(_ scope: PocketProgressScope) {
        UserDefaults.standard.removeObject(forKey: key(for: scope))
    }

    private static func key(for scope: PocketProgressScope) -> String {
        let server = Data(scope.server.absoluteString.utf8).base64EncodedString()
        let account = Data(scope.accountID.utf8).base64EncodedString()
        return "komanga.favorites.v1.\(server).\(account)"
    }

    private func canUse(_ name: String, except id: UUID? = nil) -> Bool {
        !name.isEmpty && !folders.contains {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    @discardableResult
    private func save(_ updated: [PocketFavoriteFolder]) -> Bool {
        guard let storageKey, let data = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(data, forKey: storageKey)
        folders = updated
        return true
    }
}

struct PocketFavoriteFoldersSheet: View {
    let model: PocketFavoritesModel
    var series: PocketManga? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var draftName = ""
    @State private var renamedFolder: PocketFavoriteFolder?
    @State private var deletedFolder: PocketFavoriteFolder?
    @State private var isNaming = false
    @State private var isDeleting = false
    @State private var showsNameError = false

    var body: some View {
        NavigationStack {
            List {
                if let series {
                    Section {
                        Text(series.title)
                            .font(.headline)
                    }
                    .listRowBackground(PocketTheme.paper)
                }

                Section {
                    ForEach(model.folders) { folder in
                        folderRow(folder)
                            .listRowBackground(PocketTheme.paper)
                    }
                    Button {
                        draftName = ""
                        renamedFolder = nil
                        isNaming = true
                    } label: {
                        Label("新建收藏夹", systemImage: "folder.badge.plus")
                    }
                    .listRowBackground(PocketTheme.paper)
                }
            }
            .scrollContentBackground(.hidden)
            .background(PocketTheme.canvas)
            .navigationTitle("我的收藏夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert(renamedFolder == nil ? "新建收藏夹" : "重命名收藏夹", isPresented: $isNaming) {
                TextField("收藏夹名称", text: $draftName)
                Button("取消", role: .cancel) {}
                Button("保存", action: saveName)
                    .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("无法保存收藏夹", isPresented: $showsNameError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请检查名称是否已被使用，或重新打开漫画库后再试。")
            }
            .confirmationDialog("删除收藏夹？", isPresented: $isDeleting, titleVisibility: .visible) {
                Button("删除收藏夹", role: .destructive) {
                    if let deletedFolder { model.remove(deletedFolder.id) }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func folderRow(_ folder: PocketFavoriteFolder) -> some View {
        HStack(spacing: 12) {
            if let series {
                let containsSeries = folder.seriesIDs.contains(series.id)
                Button {
                    model.toggle(seriesID: series.id, in: folder.id)
                } label: {
                    HStack(spacing: 8) {
                        Label(folder.name, systemImage: "folder")
                        Spacer(minLength: 4)
                        if containsSeries {
                            Image(systemName: "checkmark")
                                .foregroundStyle(PocketTheme.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(containsSeries ? .isSelected : [])
            } else {
                LabeledContent(folder.name, value: "\(folder.seriesIDs.count) 部")
            }

            Menu {
                Button("重命名") {
                    renamedFolder = folder
                    draftName = folder.name
                    isNaming = true
                }
                Button("删除收藏夹", role: .destructive) {
                    deletedFolder = folder
                    isDeleting = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("管理\(folder.name)")
        }
        .foregroundStyle(PocketTheme.ink)
    }

    private func saveName() {
        let saved: Bool
        if let renamedFolder {
            saved = model.rename(renamedFolder.id, to: draftName)
        } else {
            saved = model.create(name: draftName, including: series?.id)
        }
        showsNameError = !saved
    }
}
