import SwiftUI

enum TaskHierarchyAppearance {
    static func markerDepth(for item: Item) -> Int {
        // A checklist entry is a child row even when its owner is a project
        // (projects themselves do not contribute to the stored task depth).
        item.kind == .checklist ? max(2, item.listDepth) : item.listDepth
    }

    // Place the first child near its parent's title. Each additional visible
    // level needs only a small offset because its ring already identifies it.
    static func indent(for displayedDepth: Int) -> CGFloat {
        guard displayedDepth > 0 else { return 0 }
        return 18 + CGFloat(displayedDepth - 1) * 8
    }

    // One pair per child level: a dark ink for light surfaces and a lighter
    // stroke for dark surfaces. Text keeps the system's primary contrast.
    static func ringColor(depth: Int, scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch depth {
        case ...2:
            return dark ? Color(red: 0.47, green: 0.67, blue: 1.00)
                        : Color(red: 0.14, green: 0.38, blue: 0.75)
        case 3:
            return dark ? Color(red: 0.35, green: 0.78, blue: 0.72)
                        : Color(red: 0.04, green: 0.44, blue: 0.41)
        case 4:
            return dark ? Color(red: 0.74, green: 0.62, blue: 0.96)
                        : Color(red: 0.49, green: 0.32, blue: 0.70)
        default:
            return dark ? Color(red: 0.93, green: 0.73, blue: 0.44)
                        : Color(red: 0.56, green: 0.36, blue: 0.12)
        }
    }
}

struct TaskTitleFont: ViewModifier {
    @Environment(\.legibilityWeight) private var legibilityWeight
    @ScaledMetric private var pointSize: CGFloat
    private let weight: Font.Weight

    init(depth: Int) {
        let root = depth <= 1
        #if os(macOS)
        let size: CGFloat = root ? 16 : 15
        #else
        let size: CGFloat = root ? 19 : 17
        #endif
        _pointSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
        weight = root ? .semibold : .regular
    }

    init(for item: Item) {
        self.init(depth: TaskHierarchyAppearance.markerDepth(for: item))
    }

    func body(content: Content) -> some View {
        content.font(.system(size: pointSize, weight: legibilityWeight == .bold ? .bold : weight))
    }
}

struct TaskHierarchyMarker: View {
    let depth: Int
    var status: ItemStatus = .open
    var isFlagged = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let root = depth <= 1
        #if os(macOS)
        let size: CGFloat = root ? 17 : 11
        #else
        let size: CGFloat = root ? 19 : 12
        #endif
        let filled = !root && status != .open
        let onFill: Color = (scheme == .dark || prominence == .increased) ? .black : .white
        let shape = RoundedRectangle(cornerRadius: root ? 3.5 : size / 2, style: .circular)
        ZStack {
            shape.fill(filled ? stroke : .clear)
            shape.strokeBorder(stroke, lineWidth: root ? 1.3 : 1.7)
            if status != .open {
                Image(systemName: status == .completed ? "checkmark" : "minus")
                    .font(.system(size: size * 0.62, weight: .bold))
                    .foregroundStyle(filled ? onFill : Color.primary)
            }
        }
        .frame(width: size, height: size)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityHidden(true)
    }

    private var stroke: Color {
        if prominence == .increased { return .white }
        if depth <= 1 { return isFlagged ? .orange : .secondary }
        return TaskHierarchyAppearance.ringColor(depth: depth, scheme: scheme)
    }
}
