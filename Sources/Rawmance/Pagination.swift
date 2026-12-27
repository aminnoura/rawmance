import SwiftUI

/// Grids show one page of photos at a time, so folders with thousands of photos stay fast.
enum Pagination {
    /// Page size meaning "everything on one page".
    static let all = 0
    static let pageSizes = [30, 50, 100, 200, 400, all]

    static func label(_ size: Int) -> String { size == all ? "All" : "\(size)" }

    static func pageCount(total: Int, size: Int) -> Int {
        size <= 0 ? 1 : max(1, (total + size - 1) / size)
    }

    /// The page actually shown (the stored page may be past the end after filtering or deleting).
    static func clamped(_ page: Int, total: Int, size: Int) -> Int {
        min(max(page, 0), pageCount(total: total, size: size) - 1)
    }

    static func slice<T>(_ items: [T], page: Int, size: Int) -> ArraySlice<T> {
        guard size > 0 else { return items[...] }
        let p = clamped(page, total: items.count, size: size)
        let start = p * size
        return items[start..<min(start + size, items.count)]
    }

    /// Show the bar whenever some page size would split the list, so the "per page"
    /// picker stays reachable even when the current size fits everything on one page.
    static func showsBar(total: Int) -> Bool { total > (pageSizes.filter { $0 > 0 }.min() ?? 0) }

    /// Page that contains item `index`.
    static func page(containing index: Int, size: Int) -> Int { size <= 0 ? 0 : max(0, index) / size }
}

/// "‹ Page 2 of 14 ›  101–200 of 1,367  [100 per page]"
struct PaginationBar: View {
    @Binding var page: Int
    let total: Int
    @Bindable var settings = SettingsStore.shared

    var body: some View {
        let size = settings.pageSize
        let pages = Pagination.pageCount(total: total, size: size)
        let p = Pagination.clamped(page, total: total, size: size)
        let start = total == 0 ? 0 : p * size + 1
        let end = size <= 0 ? total : min((p + 1) * size, total)
        HStack(spacing: 6) {
            Button { page = 0 } label: { Image(systemName: "chevron.left.2") }
                .disabled(p == 0).help("First page")
            Button { page = p - 1 } label: { Image(systemName: "chevron.left") }
                .disabled(p == 0).help("Previous page (⌘[)")
                .keyboardShortcut("[", modifiers: .command)
            Menu("Page \(p + 1) of \(pages)") {
                ForEach(0..<pages, id: \.self) { i in
                    Button("Page \(i + 1)  (\(i * size + 1)–\(min((i + 1) * size, total)))") { page = i }
                }
            }
            .fixedSize()
            .disabled(pages <= 1)
            Button { page = p + 1 } label: { Image(systemName: "chevron.right") }
                .disabled(p >= pages - 1).help("Next page (⌘])")
                .keyboardShortcut("]", modifiers: .command)
            Button { page = pages - 1 } label: { Image(systemName: "chevron.right.2") }
                .disabled(p >= pages - 1).help("Last page")
            Text("\(start)–\(end) of \(total)").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Picker("Per page", selection: Binding(get: { settings.pageSize }, set: { newSize in
                // Keep the first photo of the current page in view.
                let first = p * settings.pageSize
                settings.pageSize = newSize
                page = Pagination.page(containing: first, size: newSize)
            })) {
                ForEach(Pagination.pageSizes, id: \.self) { Text(Pagination.label($0)).tag($0) }
            }
            .fixedSize()
            .help("Photos per page. Fewer is faster on large folders.")
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 5)
    }
}
