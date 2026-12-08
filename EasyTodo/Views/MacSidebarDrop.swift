#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

/// The top and bottom edges reorder. A project's drop in the middle of an area changes its owner.
enum SidebarDropTarget {
    case item(Item)
    case container(UUID?)

    func destination(y: CGFloat, height: CGFloat, source: Item) -> SidebarOrganization.Destination {
        switch self {
        case .container(let id):
            return .endOf(id)
        case .item(let node):
            if node.kind == .area, source.kind == .project, y >= height * 0.25, y <= height * 0.75 {
                return .endOf(node.id)
            }
            return y < height / 2 ? .before(node.id) : .after(node.id)
        }
    }
}

struct MacSidebarDrop: ViewModifier {
    static let contentType = UTType(exportedAs: "com.caorunyu.easytodo.sidebar-node")
    let target: SidebarDropTarget
    let height: CGFloat
    let organization: SidebarOrganization
    @Binding var sourceID: UUID?
    let move: (Item, SidebarOrganization.Destination) -> Bool
    @State private var hovered: SidebarOrganization.Destination?

    func body(content: Content) -> some View {
        let drop = content
            .frame(height: height)
            .contentShape(Rectangle())
            .overlay { indicator.allowsHitTesting(false) }
            .onDrop(of: [Self.contentType], delegate: SidebarDropDelegate(
                source: { organization.items.first { $0.id == sourceID } },
                destination: { target.destination(y: $0, height: height, source: $1) },
                canMove: organization.canMove,
                update: { hovered = $0 },
                perform: { item, destination in
                    hovered = nil
                    sourceID = nil
                    return move(item, destination)
                }))
        switch target {
        case .item(let item):
            drop.onDrag {
                sourceID = item.id
                let provider = NSItemProvider()
                let payload = Data(item.id.uuidString.utf8)
                provider.registerDataRepresentation(forTypeIdentifier: Self.contentType.identifier,
                                                    visibility: .ownProcess) { finish in
                    finish(payload, nil)
                    return nil
                }
                return provider
            }
        case .container:
            drop
        }
    }

    @ViewBuilder private var indicator: some View {
        switch hovered {
        case .before, .after:
            VStack(spacing: 0) {
                if case .after = hovered { Spacer(minLength: 0) }
                Rectangle().fill(Color.accentColor).frame(height: 2)
                if case .before = hovered { Spacer(minLength: 0) }
            }
        case .endOf:
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor.opacity(0.12))
                .strokeBorder(Color.accentColor, lineWidth: 1)
        case nil: EmptyView()
        }
    }
}

private struct SidebarDropDelegate: DropDelegate {
    let source: () -> Item?
    let destination: (CGFloat, Item) -> SidebarOrganization.Destination
    let canMove: (Item, SidebarOrganization.Destination) -> Bool
    let update: (SidebarOrganization.Destination?) -> Void
    let perform: (Item, SidebarOrganization.Destination) -> Bool

    func validateDrop(info: DropInfo) -> Bool { source() != nil }

    private func placement(_ info: DropInfo) -> SidebarOrganization.Destination? {
        guard let item = source() else { return nil }
        let proposed = destination(info.location.y, item)
        return canMove(item, proposed) ? proposed : nil
    }

    func dropEntered(info: DropInfo) { update(placement(info)) }
    func dropExited(info: DropInfo) { update(nil) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let next = placement(info)
        update(next)
        return DropProposal(operation: next == nil ? .forbidden : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let item = source(), let next = placement(info) else { update(nil); return false }
        return perform(item, next)
    }
}
#endif
