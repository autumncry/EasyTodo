import SwiftUI
import SwiftData

struct TagPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var catalog: [Tag]
    @FocusState private var editing: Bool
    @State private var input = ""
    @State private var errorMessage: String?
    let selected: () -> [String]
    let toggle: (String) throws -> Void

    var body: some View {
        let choices = TaskTags.choices(catalog.map(\.name) + selected())
        let selectedKeys = Set(selected().map(TaskTags.key))
        let key = TaskTags.key(input)
        let results = choices.filter { key.isEmpty || TaskTags.key($0).contains(key) }
        let exact = choices.first { TaskTags.key($0) == key }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "tag").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("输入或查找标签", text: $input)
                    .textFieldStyle(.plain)
                    .focused($editing)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier("tagPickerInput")
                    .onSubmit {
                        if key.isEmpty { dismiss() }
                        else { choose(exact ?? TaskTags.clean(input)) }
                    }
                Button("完成") { dismiss() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("tagPickerDone")
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 34)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !key.isEmpty && exact == nil {
                        Button {
                            choose(TaskTags.clean(input))
                        } label: {
                            pickerRow("创建「" + TaskTags.clean(input) + "」", icon: "plus", selected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("tagPickerCreate")
                    }
                    ForEach(results, id: \.self) { name in
                        let marked = selectedKeys.contains(TaskTags.key(name))
                        Button { choose(name) } label: {
                            pickerRow(name, icon: "tag", selected: marked)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(marked ? "已选" : "未选")
                        .accessibilityIdentifier("tagPickerOption." + name)
                    }
                }
            }
            .scrollDismissesKeyboard(.never)
            #if os(macOS)
            .frame(height: min(242, CGFloat(results.count + (exact == nil && !key.isEmpty ? 1 : 0)) * rowHeight))
            #else
            .frame(maxHeight: 300)
            #endif
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .padding(8)
        #if os(macOS)
        .frame(width: 248)
        .onExitCommand { dismiss() }
        .defaultFocus($editing, true)
        .onAppear { editing = true }
        #else
        .padding(.top, 14)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationCompactAdaptation(.sheet)
        // Keep the result rows in place when the iPhone keyboard appears or changes layout.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var rowHeight: CGFloat {
        #if os(macOS)
        30
        #else
        46
        #endif
    }

    private func pickerRow(_ name: String, icon: String, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: rowHeight - 2)
        .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }

    private func choose(_ name: String) {
        do {
            try toggle(name)
            input = ""
            errorMessage = nil
            #if os(macOS)
            editing = true
            #endif
        } catch {
            errorMessage = "标签未保存：" + error.localizedDescription
        }
    }
}

struct ItemTagPicker: View {
    @Environment(\.modelContext) private var context
    let item: Item

    var body: some View {
        TagPicker(selected: { item.tags.map(\.name) }, toggle: { name in
            try TaskTags.toggle(name, on: item, context: context)
        })
    }
}

struct TaskTagChips: View {
    let names: [String]
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(TaskTags.unique(names), id: \.self) { name in
                    Button { remove(name) } label: {
                        HStack(spacing: 4) {
                            Text("#" + name).lineLimit(1)
                            Image(systemName: "xmark").imageScale(.small)
                        }
                        .font(.caption)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除标签「" + name + "」")
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
