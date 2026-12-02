import SwiftUI

/// Two panes side by side with a draggable divider. The right pane can be hidden.
/// Drag the divider to resize; double-click (or double-tap) it to go back to 50/50.
struct ResizableSplit<Left: View, Right: View>: View {
    @Binding var fraction: Double  // share of the width given to the left pane
    var showRight: Bool
    var minLeft: CGFloat = 300
    var minRight: CGFloat = 280
    @ViewBuilder var left: () -> Left
    @ViewBuilder var right: () -> Right

    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            if showRight && width > minLeft + minRight {
                let leftWidth = clampedLeftWidth(total: width)
                HStack(spacing: 0) {
                    left().frame(width: leftWidth)
                    divider(total: width)
                    right().frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: "split")
            } else {
                left().frame(maxWidth: .infinity)
            }
        }
    }

    private func clampedLeftWidth(total: CGFloat) -> CGFloat {
        min(max(total * fraction, minLeft), total - minRight)
    }

    private func divider(total: CGFloat) -> some View {
        Rectangle()
            .fill(Color.secondary.opacity(dragging || hovering ? 0.5 : 0.25))
            .frame(width: dragging || hovering ? 2 : 1)
            .frame(maxHeight: .infinity)
            .overlay {
                // A wider invisible hit area than the 1-pt line.
                Color.clear
                    .frame(width: 10)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("split"))
                            .onChanged { v in
                                dragging = true
                                fraction = Double(min(max(v.location.x, minLeft), total - minRight) / total)
                            }
                            .onEnded { _ in dragging = false }
                    )
                    .onTapGesture(count: 2) { withAnimation { fraction = 0.5 } }
                    .onHover { inside in
                        hovering = inside
                        #if os(macOS)
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                        #endif
                    }
            }
            .accessibilityLabel("Resize panels")
    }
}
