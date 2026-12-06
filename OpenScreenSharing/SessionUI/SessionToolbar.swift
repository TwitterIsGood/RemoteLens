import Perception
import SwiftUI

struct ToolbarDock: Equatable {
    enum Edge {
        case left
        case top
    }

    let edge: Edge
    let area: CGRect

    init?(letterbox: Letterbox?, itemWidth: CGFloat) {
        guard let letterbox else { return nil }
        let thickness = itemWidth + 2 * ToolbarLayout.dockClearance
        if letterbox.left.width >= thickness {
            edge = .left
            area = letterbox.left
        } else if letterbox.top.height >= thickness {
            edge = .top
            area = letterbox.top
        } else if let top = letterbox.topBetweenCorners, top.height >= thickness {
            edge = .top
            area = top
        } else {
            return nil
        }
    }

    var length: CGFloat {
        edge == .left ? area.height : area.width
    }
}

struct FloatingToolbar: View {
    let controller: SessionController
    let plan: ToolbarPlan
    let dock: ToolbarDock?
    let closes: Bool
    let onClose: () -> Void

    @ScaledMetric(relativeTo: .body) private var itemSize = ToolbarLayout.itemSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection

    private var glassTint: Color? {
        colorScheme == .dark ? .black.opacity(0.4) : nil
    }

    var body: some View {
        #if os(iOS)
        WithPerceptionTracking {
            if let dock {
                docked(in: dock)
            } else {
                floating
            }
        }
        #else
        if let dock {
            docked(in: dock)
        }
        #endif
    }

    private func docked(in dock: ToolbarDock) -> some View {
        let left = dock.edge == .left
        let margin = min(ToolbarLayout.dockMargin, ((left ? dock.area.width : dock.area.height) - itemSize) / 2)
        return bar(left ? .vertical : .horizontal)
            .environment(\.layoutDirection, layoutDirection)
            .padding(left ? .trailing : .bottom, margin)
            .frame(width: dock.area.width, height: dock.area.height, alignment: left ? .trailing : .bottom)
            .position(x: dock.area.midX, y: dock.area.midY)
            .environment(\.layoutDirection, .leftToRight)
            #if os(iOS)
            .ignoresSafeArea()
            #endif
    }

    #if os(iOS)
    @State private var ballCenter: CGPoint?
    @State private var ballEdge: FloatingBallEdge = .right
    @State private var ballTucked = false
    @State private var ballDragStart: CGPoint?
    @State private var ballDragging = false
    @State private var ballBounds: CGSize = .zero
    @State private var ballInsets = EdgeInsets()
    @State private var hideTask: Task<Void, Never>?

    private enum FloatingBallEdge {
        case left
        case right
    }

    private static let ballDiameter: CGFloat = 44
    private static let ballTuckedDiameter: CGFloat = 34
    private static let ballHitDiameter: CGFloat = 56
    private static let ballEdgeInset: CGFloat = 10
    private static let ballHideDelay: TimeInterval = 5

    /// Safe area of the window. The floating layer itself extends past the safe area so that
    /// the ball keeps a consistent distance from the physical screen edge.
    private static var screenInsets: EdgeInsets {
        let insets = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .safeAreaInsets ?? .zero
        return EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }

    private var floating: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if controller.isToolbarVisible {
                    VStack(spacing: 0) {
                        bar(.horizontal)
                            .onGeometryChangeCompat(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                if controller.isToolbarVisible { controller.toolbarBarFrame = frame }
                            }
                            .padding(.top, ballInsets.top + Self.ballEdgeInset)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                ball(in: size)
            }
            .frame(width: size.width, height: size.height)
            .onAppear {
                ballBounds = size
                ballInsets = Self.screenInsets
                scheduleHide()
            }
            .onChangeCompat(of: size) { newSize in
                ballBounds = newSize
                ballInsets = Self.screenInsets
                clampBall(in: newSize)
            }
            .onChangeCompat(of: controller.isToolbarVisible) { visible in
                if visible {
                    hideTask?.cancel()
                    revealBall()
                } else {
                    scheduleHide()
                }
            }
        }
        .ignoresSafeArea()
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
            controller.toolbarHandleFrame = nil
        }
    }

    private func ball(in size: CGSize) -> some View {
        let center = ballPosition(in: size)
        let diameter = ballTucked ? Self.ballTuckedDiameter : Self.ballDiameter
        return Image(systemName: controller.isToolbarVisible ? "chevron.compact.down" : "chevron.compact.up")
            .font(.system(size: ballTucked ? 12.5 : 14, weight: .heavy))
            .foregroundStyle(.primary)
            .frame(width: diameter, height: diameter)
            .glassEffectCompat(tint: glassTint, in: Circle())
            .frame(width: Self.ballHitDiameter, height: Self.ballHitDiameter)
            .contentShape(Circle())
            .onTapGesture { tapBall() }
            .gesture(ballGesture(in: size))
            .onGeometryChangeCompat(for: CGRect.self) { $0.frame(in: .global) } action: { controller.toolbarHandleFrame = $0 }
            .allowsHitTesting(!controller.isPointerLocked)
            .hoverEffect()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(controller.isToolbarVisible ? "Hide Toolbar" : "Show Toolbar"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tapBall() }
            .position(x: center.x, y: center.y)
    }

    private func ballGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                hideTask?.cancel()
                if ballDragStart == nil {
                    ballDragStart = ballPosition(in: size)
                }
                ballDragging = true
                guard let start = ballDragStart else { return }
                ballTucked = false
                ballCenter = clamped(
                    CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height),
                    in: size)
            }
            .onEnded { _ in
                ballDragStart = nil
                ballDragging = false
                guard ballCenter != nil else { return }
                snapBall(in: size)
                scheduleHide()
            }
    }

    private func tapBall() {
        revealBall()
        controller.toggleToolbar()
    }

    private func ballPosition(in size: CGSize) -> CGPoint {
        ballCenter ?? CGPoint(
            x: size.width - Self.ballEdgeInset - Self.ballDiameter / 2,
            y: min(max(size.height * 0.55, topLimit(in: size)), bottomLimit(in: size)))
    }

    private func topLimit(in size: CGSize) -> CGFloat {
        min(ballInsets.top + Self.ballEdgeInset + Self.ballDiameter / 2, size.height / 2)
    }

    private func bottomLimit(in size: CGSize) -> CGFloat {
        max(topLimit(in: size), size.height - ballInsets.bottom - Self.ballEdgeInset - Self.ballDiameter / 2)
    }

    private func clamped(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let radius = Self.ballDiameter / 2
        let minX = Self.ballEdgeInset + radius
        let maxX = max(minX, size.width - Self.ballEdgeInset - radius)
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, topLimit(in: size)), bottomLimit(in: size)))
    }

    private func clampBall(in size: CGSize) {
        guard let current = ballCenter else { return }
        let y = min(max(current.y, topLimit(in: size)), bottomLimit(in: size))
        if ballTucked {
            ballCenter = CGPoint(
                x: edgeX(for: ballEdge, in: size, diameter: Self.ballTuckedDiameter), y: y)
        } else {
            ballCenter = clamped(CGPoint(x: current.x, y: y), in: size)
        }
    }

    /// Horizontal center for a ball of `diameter` snapped to `edge`. The circle and its
    /// chevron always share this center, so the collapsed ball stays concentric.
    private func edgeX(for edge: FloatingBallEdge, in size: CGSize, diameter: CGFloat) -> CGFloat {
        edge == .left
            ? Self.ballEdgeInset + diameter / 2
            : size.width - Self.ballEdgeInset - diameter / 2
    }

    private func snapBall(in size: CGSize) {
        let center = clamped(ballPosition(in: size), in: size)
        let edge: FloatingBallEdge = center.x < size.width / 2 ? .left : .right
        let x = edgeX(for: edge, in: size, diameter: Self.ballDiameter)
        withAnimation(.smoothCompat(duration: 0.25)) {
            ballEdge = edge
            ballTucked = false
            ballCenter = CGPoint(x: x, y: center.y)
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(seconds: Self.ballHideDelay)
            guard !Task.isCancelled, !ballDragging, !controller.isToolbarVisible else { return }
            tuckBall()
        }
    }

    private func tuckBall() {
        let size = ballBounds
        guard size.width > 0 else { return }
        let y = min(max(ballPosition(in: size).y, topLimit(in: size)), bottomLimit(in: size))
        withAnimation(.smoothCompat(duration: 0.3)) {
            ballTucked = true
            ballCenter = CGPoint(
                x: edgeX(for: ballEdge, in: size, diameter: Self.ballTuckedDiameter), y: y)
        }
    }

    private func revealBall() {
        guard ballTucked else { return }
        let size = ballBounds
        guard size.width > 0 else {
            ballTucked = false
            return
        }
        let x = edgeX(for: ballEdge, in: size, diameter: Self.ballDiameter)
        withAnimation(.smoothCompat(duration: 0.25)) {
            ballTucked = false
            ballCenter = CGPoint(x: x, y: ballPosition(in: size).y)
        }
    }
    #endif

    private func bar(_ axis: Axis) -> some View {
        GlassEffectContainerCompat(spacing: 0) {
            AxisStack(axis, spacing: ToolbarLayout.capsuleGroupSpacing) {
                if closes {
                    Button(role: .closeCompat, action: onClose) {
                        Label("Disconnect", systemImage: "xmark")
                    }
                    .accessibilityShowsLargeContentViewer()
                    .glassEffectCompat(tint: glassTint, in: Circle())
                }
                if !plan.inBar.isEmpty {
                    AxisStack(axis, spacing: 0) {
                        ForEach(plan.inBar) { command in
                            SessionCommandView(command: command, controller: controller, style: .barItem)
                                .accessibilityShowsLargeContentViewer()
                                #if os(macOS)
                                .help(String(localized: command.title))
                                #endif
                        }
                    }
                    .padding(axis == .vertical ? .vertical : .horizontal, ToolbarLayout.capsuleGroupPadding)
                    .glassEffectCompat(tint: glassTint, in: Capsule())
                }
                #if os(iOS)
                Menu {
                    SessionMoreMenuContent(controller: controller)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .resolutionPopover(
                    controller: controller,
                    isPresented: Binding(
                        get: { controller.isShowingResolution && !plan.inBar.contains(.resolution) },
                        set: { controller.isShowingResolution = $0 }))
                .accessibilityShowsLargeContentViewer()
                .glassEffectCompat(tint: glassTint, in: Circle())
                #else
                Button {
                    controller.isCustomizingToolbar = true
                } label: {
                    Label("Customize Toolbar…", systemImage: "slider.horizontal.3")
                }
                .help("Customize Toolbar")
                .glassEffectCompat(tint: glassTint, in: Circle())
                #endif
            }
        }
        .menuOrderFixedCompat()
        .labelStyle(ItemLabelStyle(size: itemSize))
        .buttonStyle(.plain)
        #if os(iOS)
        .font(.body.weight(.medium))
        #else
        .menuIndicator(.hidden)
        .font(.title2.weight(.medium))
        #endif
        .fixedSize()
    }

    struct ItemLabelStyle: LabelStyle {
        let size: CGFloat

        func makeBody(configuration: Configuration) -> some View {
            Label(configuration)
                .labelStyle(.iconOnly)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
                #if os(iOS)
                .contentShape(.hoverEffect, Circle())
                .hoverEffect(.highlight)
                #endif
        }
    }
}
