import AppKit
import CoreImage
import LyrisKit
import Metal
import QuartzCore
import SwiftUI

/// Native Metal optical glass lens surface for macOS (SwiftUI + `CAMetalLayer`).
///
/// Optical math — rounded-rect SDF curved bezel refraction (`pull = bend * (1 - sqrt((2 - x) * x))`),
/// 7-tap spectral chromatic dispersion, inner bevel depth shading, Fresnel rim light,
/// and warm caustic bounce — is ported to native Metal from `bilalgursen/liquid-glass` (MIT License).
///
/// Renders strictly on demand (0% GPU while idle): redraws only when geometry,
/// artwork, slider settings, or pointer hover light angle change.
struct PrismGlassSurface: View {
    enum Mode: Equatable {
        /// Transparent interior + sculpted optical bezel, chromatic prism edge sheen,
        /// Fresnel rim, and pointer-reactive light glint layered over macOS WindowServer glass.
        case overlayRim
        /// Full GPU refractive lens bending and dispersing the live album cover
        /// (or procedural warm-vinyl brand light when no cover is present).
        case refractiveBackdrop
    }

    let mode: Mode
    let cornerRadius: CGFloat
    /// 0 (clearest crystal lens) ... 1 (deep frosted glass).
    let level: Double
    var tint: Color?
    var artwork: Artwork?
    /// Dynamic Island uses flat top corners and rounded bottom corners.
    var flatTopCorners = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        let optics = PrismGlassOptics(level)
        if rendersStatically {
            staticFallback(optics: optics)
        } else {
            PrismGlassMetalRepresentable(
                mode: mode,
                cornerRadius: cornerRadius,
                optics: optics,
                tint: tint,
                artwork: artwork,
                isDark: colorScheme == .dark,
                flatTopCorners: flatTopCorners
            )
        }
    }

    @ViewBuilder
    private func staticFallback(optics: PrismGlassOptics) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: flatTopCorners ? 0 : cornerRadius,
            bottomLeadingRadius: cornerRadius,
            bottomTrailingRadius: cornerRadius,
            topTrailingRadius: flatTopCorners ? 0 : cornerRadius,
            style: .continuous
        )
        ZStack {
            if mode == .refractiveBackdrop {
                if artwork != nil {
                    ArtworkBackdrop(artwork: artwork, shade: 0.14)
                        .clipShape(shape)
                } else {
                    BrandBackdrop()
                        .clipShape(shape)
                }
            }
            if let tint {
                shape.fill(tint.opacity(optics.bodyTintOpacity * 0.65))
            }
            // Chromatic prism edge + Fresnel specular rim fallback for static ImageRenderer.
            shape.strokeBorder(
                AngularGradient(
                    colors: [
                        Color.white.opacity(0.65 * optics.rimIntensity),
                        BrandBackdrop.coral.opacity(0.45 * optics.causticIntensity),
                        Color.white.opacity(0.18 * optics.rimIntensity),
                        BrandBackdrop.teal.opacity(0.48 * optics.causticIntensity),
                        BrandBackdrop.magenta.opacity(0.32 * optics.causticIntensity),
                        Color.white.opacity(0.65 * optics.rimIntensity),
                    ],
                    center: .center,
                    angle: .degrees(-35)
                ),
                lineWidth: 1.25
            )
            shape.inset(by: 1.5)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.28 * optics.rimIntensity),
                            Color.clear,
                            Color.black.opacity(0.18 * optics.innerShading),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2
                )
        }
        .allowsHitTesting(false)
    }
}

/// Spring-traveling optical glass pill for segmented tabs and filter controls,
/// inspired by `bilalgursen/liquid-glass` `GlassTabs`.
struct PrismLensPill: View {
    var cornerRadius: CGFloat = 10
    var accent: Color = BrandBackdrop.coral

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.20),
                        accent.opacity(0.22),
                        Color.white.opacity(0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            // Subtle inner curved top specular reflection.
            shape.inset(by: 1)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.18),
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            // Crisp chromatic Fresnel rim.
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.62),
                        accent.opacity(0.48),
                        BrandBackdrop.teal.opacity(0.28),
                        Color.white.opacity(0.32),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        }
        .shadow(color: accent.opacity(0.24), radius: 8, y: 2)
    }
}

private struct PrismLensMotionEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether `PrismSlidingLensBar` plays the magnifying liquid-glass droplet glide & drag scrub.
    var prismLensMotionEnabled: Bool {
        get { self[PrismLensMotionEnabledKey.self] }
        set { self[PrismLensMotionEnabledKey.self] = newValue }
    }
}

/// Interactive sliding optical-crystal lens bar ported from `bilalgursen/liquid-glass`
/// (`glass-lens.tsx` + `controls/glass/physics.ts`, MIT License).
///
/// - Supports both single-click spring glides AND direct press-and-drag scrubbing across items.
/// - While moving or dragged, the pill lifts off the surface, turns crystal-clear transparent,
///   stretches elastically with velocity, and optically magnifies/brightens underlying icons and
///   labels inside its curved meniscus rim, then blooms softly on arrival.
/// - Zero CPU/GPU work while at rest (spring ticker stops cleanly once settled).
struct PrismSlidingLensBar<Option: Hashable & Identifiable, LabelContent: View>: View {
    let options: [Option]
    @Binding var selection: Option
    var cornerRadius: CGFloat = 10
    var spacing: CGFloat = 4
    var accent: Color = BrandBackdrop.coral
    var commitsLiveWhileDragging = true
    @ViewBuilder let label: (_ option: Option, _ isSelected: Bool, _ isHovering: Bool) -> LabelContent

    @State private var controller = PrismSlidingLensController()
    @State private var hoveredOption: Option?
    @State private var barSize: CGSize = .zero
    @Environment(\.rendersStatically) private var rendersStatically
    @Environment(\.prismLensMotionEnabled) private var prismLensMotionEnabled

    var body: some View {
        let count = max(1, options.count)
        let selectedIndex = options.firstIndex(of: selection) ?? 0

        if rendersStatically {
            staticBar(selectedIndex: selectedIndex)
        } else if !prismLensMotionEnabled {
            instantBar(selectedIndex: selectedIndex)
        } else {
            GeometryReader { proxy in
                let size = proxy.size
                let totalSpacing = spacing * CGFloat(max(0, count - 1))
                let slotWidth = max(1, (size.width - totalSpacing) / CGFloat(count))
                let targetCenterX = slotCenterX(index: selectedIndex, slotWidth: slotWidth)

                let lensCenterX = controller.isInitialized ? controller.centerX : targetCenterX
                let press = controller.press
                let glow = controller.landingGlow
                let stretch = PrismLensSpring.dropletStretch(velocityX: controller.velocityX)
                let liveClear = min(1.0, max(0.0, press))
                let isTravelingOrDragging = controller.isDragging || liveClear > 0.04

                let baseW = slotWidth + 6.0 * liveClear
                let baseH = size.height + 4.0 * liveClear
                let lensW = baseW * CGFloat(stretch.scaleX)
                let lensH = baseH * CGFloat(stretch.scaleY)
                let lensRadius = min(cornerRadius + 3.0 * liveClear, lensH * 0.48)
                let lensShape = RoundedRectangle(cornerRadius: lensRadius, style: .continuous)

                ZStack {
                    // 1) Resting snug optical pill sits BEHIND the tab icons/labels so text stays 100% crisp at rest.
                    let restOpacity = max(0, 1.0 - liveClear * 0.88)
                    if restOpacity > 0.01 {
                        PrismLensPill(cornerRadius: cornerRadius, accent: accent)
                            .frame(width: slotWidth, height: size.height)
                            .position(x: lensCenterX, y: size.height / 2)
                            .opacity(restOpacity)
                            .allowsHitTesting(false)
                    }

                    // 2) Base track of options.
                    HStack(spacing: spacing) {
                        ForEach(options) { option in
                            let isSelected = option == selection && !isTravelingOrDragging
                            let isHovering = hoveredOption == option
                            label(option, isSelected, isHovering)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background {
                                    if isHovering && option != selection && !controller.isDragging {
                                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                            .fill(Color.white.opacity(0.07))
                                    }
                                }
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside {
                                        hoveredOption = option
                                    } else if hoveredOption == option {
                                        hoveredOption = nil
                                    }
                                }
                        }
                    }
                    .opacity(1.0 - 0.14 * liveClear)

                    // 3) Live transparent magnifying crystal droplet (refraction + chromatic edge + arrival glint).
                    if liveClear > 0.01 || glow > 0.01 {
                        ZStack {
                            // Subtle clear-water optical interior + floating shadow.
                            lensShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.black.opacity(0.18 * liveClear),
                                            accent.opacity(0.08 * liveClear),
                                            Color.black.opacity(0.14 * liveClear),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .shadow(
                                    color: Color.black.opacity(0.32 * liveClear),
                                    radius: 10 * liveClear,
                                    y: 4 * liveClear
                                )

                            // Magnified optical pass-through of the underlying icons & labels,
                            // strictly clipped inside the curved sliding droplet boundary!
                            let anchorX = size.width > 1 ? min(max(lensCenterX / size.width, 0), 1) : 0.5
                            let magScale = 1.0 + 0.11 * liveClear
                            let chromaShift = CGFloat(min(1.2, abs(controller.velocityX) / 950.0)) * liveClear
                            ZStack {
                                if chromaShift > 0.15 {
                                    magnifiedRow
                                        .colorMultiply(Color(red: 1.0, green: 0.72, blue: 0.68))
                                        .opacity(0.35 * liveClear)
                                        .offset(x: -chromaShift)
                                    magnifiedRow
                                        .colorMultiply(Color(red: 0.68, green: 0.96, blue: 1.0))
                                        .opacity(0.35 * liveClear)
                                        .offset(x: chromaShift)
                                }
                                magnifiedRow
                            }
                            .frame(width: size.width, height: size.height)
                            .scaleEffect(x: magScale, y: magScale, anchor: UnitPoint(x: anchorX, y: 0.5))
                            .offset(x: size.width / 2 - lensCenterX, y: 0)
                            .frame(width: lensW, height: lensH)
                            .clipShape(lensShape)

                            // Curved top meniscus wet-glass reflection.
                            lensShape
                                .inset(by: 1.0)
                                .fill(
                                    LinearGradient(
                                        stops: [
                                            .init(color: Color.white.opacity(0.34 * liveClear + 0.18 * glow), location: 0.0),
                                            .init(color: Color.white.opacity(0.06 * liveClear), location: 0.36),
                                            .init(color: Color.clear, location: 0.58),
                                            .init(color: Color.white.opacity(0.10 * liveClear), location: 1.0),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            // Sculpted iridescent Fresnel prism rim.
                            lensShape
                                .strokeBorder(
                                    AngularGradient(
                                        colors: [
                                            Color.white.opacity(0.86 * liveClear + 0.55 * glow),
                                            BrandBackdrop.coral.opacity(0.62 * liveClear + 0.45 * glow),
                                            Color.white.opacity(0.28 * liveClear),
                                            BrandBackdrop.teal.opacity(0.66 * liveClear + 0.40 * glow),
                                            BrandBackdrop.magenta.opacity(0.42 * liveClear),
                                            Color.white.opacity(0.86 * liveClear + 0.55 * glow),
                                        ],
                                        center: .center,
                                        angle: .degrees(-35 + Double(lensCenterX) * 0.18)
                                    ),
                                    lineWidth: 1.15
                                )
                        }
                        .frame(width: lensW, height: lensH)
                        .position(x: lensCenterX, y: size.height / 2)
                        .allowsHitTesting(false)
                    }
                }
                .overlay {
                    // AppKit overlay with `mouseDownCanMoveWindow = false` so pressing & dragging
                    // across the sliding lens bar never gets hijacked by the Settings window's
                    // `isMovableByWindowBackground = true`.
                    LensScrubHitArea(
                        onHoverX: { x in
                            if let x {
                                let idx = indexForX(x, slotWidth: slotWidth, count: count)
                                hoveredOption = options[idx]
                            } else {
                                hoveredOption = nil
                            }
                        },
                        onDown: { x in
                            let minX = slotWidth / 2
                            let maxX = max(minX, size.width - slotWidth / 2)
                            let clampedX = min(max(x, minX), maxX)
                            let idx = indexForX(clampedX, slotWidth: slotWidth, count: count)
                            let tapped = options[idx]
                            if tapped != selection {
                                // Commit selection immediately on mouseDown so single-click feels
                                // instant (0ms wait) while launching the snappy optical droplet glide!
                                selection = tapped
                                let target = slotCenterX(index: idx, slotWidth: slotWidth)
                                controller.slide(to: target, slotWidth: slotWidth)
                            } else {
                                // Pressing the active tab swells it smoothly, ready to scrub left/right.
                                controller.beginPress(slotWidth: slotWidth)
                            }
                        },
                        onDrag: { x in
                            let minX = slotWidth / 2
                            let maxX = max(minX, size.width - slotWidth / 2)
                            let clampedX = min(max(x, minX), maxX)
                            controller.updateDrag(to: clampedX, slotWidth: slotWidth)
                            if commitsLiveWhileDragging {
                                let idx = indexForX(clampedX, slotWidth: slotWidth, count: count)
                                if options[idx] != selection {
                                    selection = options[idx]
                                }
                            }
                        },
                        onUp: { x in
                            let minX = slotWidth / 2
                            let maxX = max(minX, size.width - slotWidth / 2)
                            let clampedX = min(max(x, minX), maxX)
                            let idx = indexForX(clampedX, slotWidth: slotWidth, count: count)
                            let chosen = options[idx]
                            let target = slotCenterX(index: idx, slotWidth: slotWidth)
                            let wasDragging = controller.isDragging
                            if chosen != selection {
                                selection = chosen
                            }
                            controller.endInteraction(targetX: target, slotWidth: slotWidth, wasDragging: wasDragging)
                        }
                    )
                }
                .onAppear {
                    barSize = size
                    controller.snap(to: targetCenterX, slotWidth: slotWidth)
                }
                .onChange(of: size) { _, newSize in
                    barSize = newSize
                    let newSlot = max(1, (newSize.width - totalSpacing) / CGFloat(count))
                    controller.snap(to: slotCenterX(index: selectedIndex, slotWidth: newSlot), slotWidth: newSlot)
                }
                .onChange(of: selection) { _, newSelection in
                    let idx = options.firstIndex(of: newSelection) ?? 0
                    let target = slotCenterX(index: idx, slotWidth: slotWidth)
                    if !controller.isDragging {
                        controller.slide(to: target, slotWidth: slotWidth)
                    }
                }
            }
        }
    }

    private var magnifiedRow: some View {
        HStack(spacing: spacing) {
            ForEach(options) { option in
                label(option, true, false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func instantBar(selectedIndex: Int) -> some View {
        HStack(spacing: spacing) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                let isSelected = index == selectedIndex
                let isHovering = hoveredOption == option
                Button {
                    selection = option
                } label: {
                    label(option, isSelected, isHovering)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                PrismLensPill(cornerRadius: cornerRadius, accent: accent)
                            } else if isHovering {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(Color.white.opacity(0.08))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { inside in
                    if inside {
                        hoveredOption = option
                    } else if hoveredOption == option {
                        hoveredOption = nil
                    }
                }
            }
        }
    }

    private func staticBar(selectedIndex: Int) -> some View {
        HStack(spacing: spacing) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                let isSelected = index == selectedIndex
                label(option, isSelected, false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if isSelected {
                            PrismLensPill(cornerRadius: cornerRadius, accent: accent)
                        }
                    }
            }
        }
    }

    private func slotCenterX(index: Int, slotWidth: CGFloat) -> CGFloat {
        CGFloat(index) * (slotWidth + spacing) + slotWidth / 2
    }

    private func indexForX(_ x: CGFloat, slotWidth: CGFloat, count: Int) -> Int {
        let step = max(1, slotWidth + spacing)
        let raw = Int(floor(x / step))
        return min(max(0, raw), max(0, count - 1))
    }
}

@MainActor
@Observable
private final class PrismSlidingLensController {
    private(set) var isInitialized = false
    private(set) var centerX: CGFloat = 0
    private(set) var velocityX: Double = 0
    private(set) var press: Double = 0
    private(set) var landingGlow: Double = 0
    private(set) var isDragging = false

    @ObservationIgnored private var springX = PrismLensSpring()
    @ObservationIgnored private var springPress = PrismLensSpring()
    @ObservationIgnored private var targetX: Double = 0
    @ObservationIgnored private var slotWidth: Double = 80
    @ObservationIgnored private var isPressedDown = false
    @ObservationIgnored private var wasTraveling = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick: TimeInterval = 0

    deinit {
        timer?.invalidate()
    }

    func snap(to x: CGFloat, slotWidth: CGFloat) {
        self.slotWidth = max(1, Double(slotWidth))
        targetX = Double(x)
        springX = PrismLensSpring(position: Double(x), velocity: 0)
        centerX = x
        velocityX = 0
        isInitialized = true
    }

    func beginPress(slotWidth: CGFloat) {
        self.slotWidth = max(1, Double(slotWidth))
        isPressedDown = true
        ensureTicker()
    }

    func updateDrag(to x: CGFloat, slotWidth: CGFloat) {
        self.slotWidth = max(1, Double(slotWidth))
        isDragging = true
        isPressedDown = true
        targetX = Double(x)
        ensureTicker()
    }

    func slide(to x: CGFloat, slotWidth: CGFloat) {
        self.slotWidth = max(1, Double(slotWidth))
        if !isInitialized {
            snap(to: x, slotWidth: slotWidth)
            return
        }
        targetX = Double(x)
        if abs(springX.position - targetX) > self.slotWidth * 0.08 {
            wasTraveling = true
        }
        ensureTicker()
    }

    func endInteraction(targetX x: CGFloat, slotWidth: CGFloat, wasDragging: Bool) {
        self.slotWidth = max(1, Double(slotWidth))
        isDragging = false
        isPressedDown = false
        targetX = Double(x)
        if wasDragging || abs(springX.position - targetX) > self.slotWidth * 0.08 {
            wasTraveling = true
        }
        ensureTicker()
    }

    private func ensureTicker() {
        guard timer == nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(1.0 / 120.0, min(now - lastTick, 1.0 / 24.0))
        lastTick = now

        // Snappy click glide (omega 30, zeta 0.80) eliminates single-click lag while
        // keeping silky direct-tracking drag physics (omega 36, zeta 0.86).
        let omegaX = isDragging ? 36.0 : 30.0
        let zetaX = isDragging ? 0.86 : 0.80
        let movingX = springX.step(target: targetX, omega: omegaX, zeta: zetaX, dt: dt)

        let traveling = !isDragging && abs(springX.position - targetX) > slotWidth * 0.14
        if wasTraveling && !traveling && !isPressedDown {
            landingGlow = 0.80
            wasTraveling = false
        }

        let wantClearLens = isPressedDown || isDragging || traveling
        let movingPress = springPress.step(target: wantClearLens ? 1.0 : 0.0, omega: 24.0, zeta: 0.74, dt: dt)

        if landingGlow > 0.005 {
            landingGlow = max(0, landingGlow - dt * 2.8)
        } else {
            landingGlow = 0
        }

        centerX = CGFloat(springX.position)
        velocityX = springX.velocity
        press = max(0, min(1.15, springPress.position))

        if !isDragging && !isPressedDown && !movingX && !movingPress && landingGlow <= 0 {
            timer?.invalidate()
            timer = nil
            velocityX = 0
            press = 0
            landingGlow = 0
        }
    }
}

/// AppKit mouse & hover hit overlay for `PrismSlidingLensBar`.
/// Sets `mouseDownCanMoveWindow = false` so dragging the liquid-glass lens across tabs
/// never accidentally drags the parent Settings window.
private struct LensScrubHitArea: NSViewRepresentable {
    var onHoverX: (CGFloat?) -> Void
    var onDown: (CGFloat) -> Void
    var onDrag: (CGFloat) -> Void
    var onUp: (CGFloat) -> Void

    func makeNSView(context: Context) -> LensScrubNSView {
        let view = LensScrubNSView()
        update(view)
        return view
    }

    func updateNSView(_ view: LensScrubNSView, context: Context) {
        update(view)
    }

    private func update(_ view: LensScrubNSView) {
        view.onHoverX = onHoverX
        view.onDown = onDown
        view.onDrag = onDrag
        view.onUp = onUp
    }
}

private final class LensScrubNSView: NSView {
    var onHoverX: ((CGFloat?) -> Void)?
    var onDown: ((CGFloat) -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onUp: ((CGFloat) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var downX: CGFloat = 0
    private var hasDragged = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverX?(localX(event))
    }

    override func mouseMoved(with event: NSEvent) {
        onHoverX?(localX(event))
    }

    override func mouseExited(with event: NSEvent) {
        onHoverX?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        let x = localX(event)
        downX = x
        hasDragged = false
        onDown?(x)
    }

    override func mouseDragged(with event: NSEvent) {
        let x = localX(event)
        if abs(x - downX) >= 3 || hasDragged {
            hasDragged = true
            onDrag?(x)
        }
    }

    override func mouseUp(with event: NSEvent) {
        onUp?(localX(event))
        hasDragged = false
    }

    private func localX(_ event: NSEvent) -> CGFloat {
        convert(event.locationInWindow, from: nil).x
    }
}

// MARK: - Metal Uniforms & Shared Pipeline

private struct PrismGlassUniforms {
    /// `(widthPt, heightPt, cornerRadiusPt, scaleFactor)`
    var sizeAndRadius: SIMD4<Float>
    /// `(bevelWidth, refractionPull, dispersion, frostMix)`
    var opticsA: SIMD4<Float>
    /// `(bodyTintOpacity, rimIntensity, innerShading, causticIntensity)`
    var opticsB: SIMD4<Float>
    /// `(lightDirX, lightDirY, hasBackdrop, isDark)`
    var lightAndFlags: SIMD4<Float>
    /// `(tintR, tintG, tintB, tintAlpha)`
    var tintRGBA: SIMD4<Float>
    /// `(texWidth, texHeight, hoverBoost, flatTopCorners)`
    var extra: SIMD4<Float>
}

@MainActor
private final class PrismGlassMetalPipeline {
    static let shared = PrismGlassMetalPipeline()

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let pipelineState: MTLRenderPipelineState?
    let samplerState: MTLSamplerState?
    let fallbackTexture: MTLTexture?

    private var cachedArtworkImageID: ObjectIdentifier?
    private var cachedSharpTexture: MTLTexture?
    private var cachedFrostedTexture: MTLTexture?
    private let ciContext: CIContext?

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            self.device = nil
            self.commandQueue = nil
            self.pipelineState = nil
            self.samplerState = nil
            self.fallbackTexture = nil
            self.ciContext = nil
            return
        }
        self.device = device
        self.commandQueue = queue
        self.ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.mipFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        self.samplerState = device.makeSamplerState(descriptor: samplerDesc)

        // 1x1 dummy texture so the fragment shader always has a valid binding.
        let dummyDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        let dummy = device.makeTexture(descriptor: dummyDesc)
        var px: [UInt8] = [0, 0, 0, 0]
        dummy?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        self.fallbackTexture = dummy

        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            guard let vertexFn = library.makeFunction(name: "prismGlassVertex"),
                  let fragmentFn = library.makeFunction(name: "prismGlassFragment") else {
                self.pipelineState = nil
                return
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertexFn
            desc.fragmentFunction = fragmentFn
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = false
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            self.pipelineState = nil
        }
    }

    /// Uploads a lightly softened texture + a true CoreImage Gaussian-blurred
    /// bokeh texture once per unique `NSImage` instance (eliminating discrete
    /// multi-tap blur ghosting on high-contrast album typography).
    func textures(for artwork: Artwork?) -> (sharp: MTLTexture, frosted: MTLTexture, size: CGSize)? {
        guard let device, let image = artwork?.image else { return nil }
        let id = ObjectIdentifier(image)
        if cachedArtworkImageID == id,
           let sharp = cachedSharpTexture,
           let frosted = cachedFrostedTexture {
            return (sharp, frosted, CGSize(width: sharp.width, height: sharp.height))
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        // Downsample very large covers to 512px max for fast GPU texture upload & silky sampling.
        let maxSide = 512
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }
        let scale = min(1.0, Double(maxSide) / Double(max(srcW, srcH)))
        let width = max(1, Int((Double(srcW) * scale).rounded()))
        let height = max(1, Int((Double(srcH) * scale).rounded()))

        guard let sharp = makeTexture(from: cgImage, width: width, height: height, blurRadius: 2.0, device: device) else {
            return nil
        }
        let frosted = makeTexture(from: cgImage, width: width, height: height, blurRadius: 28.0, device: device) ?? sharp

        cachedArtworkImageID = id
        cachedSharpTexture = sharp
        cachedFrostedTexture = frosted
        return (sharp, frosted, CGSize(width: width, height: height))
    }

    private func makeTexture(
        from cgImage: CGImage,
        width: Int,
        height: Int,
        blurRadius: Double,
        device: MTLDevice
    ) -> MTLTexture? {
        let renderedCG: CGImage
        if blurRadius > 0.1, let ciContext {
            let base = CIImage(cgImage: cgImage)
            let sx = CGFloat(width) / max(base.extent.width, 1)
            let sy = CGFloat(height) / max(base.extent.height, 1)
            let scaled = base.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            let extent = CGRect(x: 0, y: 0, width: width, height: height)
            let blurred = scaled
                .clampedToExtent()
                .applyingGaussianBlur(sigma: blurRadius)
                .cropped(to: extent)
            renderedCG = ciContext.createCGImage(blurred, from: extent) ?? cgImage
        } else {
            renderedCG = cgImage
        }

        let bytesPerRow = width * 4
        var raw = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &raw,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(renderedCG, in: CGRect(x: 0, y: 0, width: width, height: height))

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        texDesc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: texDesc) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: raw,
            bytesPerRow: bytesPerRow
        )
        return texture
    }

    // Native Metal port of the MIT-licensed optical bezel & specular model from
    // `bilalgursen/liquid-glass` (`src/components/liquid-glass/engine.ts`).
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 sizeAndRadius;   // (w, h, r, scale)
        float4 opticsA;         // (bevelWidth, refractionPull, dispersion, frostMix)
        float4 opticsB;         // (bodyTintOpacity, rimIntensity, innerShading, causticIntensity)
        float4 lightAndFlags;   // (lightDirX, lightDirY, hasBackdrop, isDark)
        float4 tintRGBA;        // (r, g, b, tintAlpha)
        float4 extra;           // (texW, texH, hoverBoost, flatTopCorners)
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut prismGlassVertex(uint vid [[vertex_id]]) {
        constexpr float2 positions[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        float2 p = positions[vid];
        out.position = float4(p, 0.0, 1.0);
        // Top-left origin UV (0,0 at top-left, 1,1 at bottom-right).
        out.uv = float2((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5);
        return out;
    }

    // Signed distance to a rounded box whose top corners may be square (Dynamic Island).
    static float roundRectSDF(float2 p, float2 halfSize, float radius, float flatTop) {
        float r = (flatTop > 0.5 && p.y < 0.0) ? 0.0 : radius;
        r = min(r, min(halfSize.x, halfSize.y));
        float2 q = abs(p) - (halfSize - float2(r));
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    // Procedural Lyris brand backdrop (warm vinyl dark base + coral/magenta/teal glow)
    // used when refractiveBackdrop mode has no album artwork texture.
    static float3 sampleProceduralBrand(float2 uv) {
        float3 baseTop = float3(0.118, 0.105, 0.145);
        float3 baseBot = float3(0.038, 0.033, 0.050);
        float3 col = mix(baseTop, baseBot, clamp(uv.y, 0.0, 1.0));

        float2 d1 = uv - float2(0.45, 0.06);
        float g1 = exp(-dot(d1, d1) * 4.2);
        col += float3(1.0, 0.478, 0.302) * (0.58 * g1);

        float2 d2 = uv - float2(0.72, 0.24);
        float g2 = exp(-dot(d2, d2) * 5.0);
        col += float3(0.706, 0.290, 0.839) * (0.36 * g2);

        float2 d3 = uv - float2(0.92, 0.62);
        float g3 = exp(-dot(d3, d3) * 4.5);
        col += float3(0.122, 0.710, 0.678) * (0.38 * g3);

        float2 d4 = uv - float2(0.12, 0.85);
        float g4 = exp(-dot(d4, d4) * 5.2);
        col += float3(0.96, 0.62, 0.34) * (0.22 * g4);
        return col;
    }

    static float3 sampleCover(
        float2 uv,
        texture2d<float> sharpTex,
        texture2d<float> frostedTex,
        float frostAmount,
        sampler s,
        float2 viewSize,
        float2 texSize
    ) {
        if (texSize.x <= 1.5 || texSize.y <= 1.5) {
            return sampleProceduralBrand(uv);
        }
        // Aspect-fill crop matching SwiftUI `.aspectRatio(contentMode: .fill)`.
        float viewAspect = viewSize.x / max(viewSize.y, 1.0);
        float texAspect = texSize.x / max(texSize.y, 1.0);
        float2 fillUV = uv;
        if (viewAspect > texAspect) {
            float scaleY = texAspect / viewAspect;
            fillUV.y = (uv.y - 0.5) * scaleY + 0.5;
        } else {
            float scaleX = viewAspect / texAspect;
            fillUV.x = (uv.x - 0.5) * scaleX + 0.5;
        }
        fillUV = clamp(fillUV, float2(0.002), float2(0.998));
        float3 sharp = sharpTex.sample(s, fillUV).rgb;
        float3 frosted = frostedTex.sample(s, fillUV).rgb;
        return mix(sharp, frosted, clamp(frostAmount, 0.0, 1.0));
    }

    fragment float4 prismGlassFragment(
        VertexOut in [[stage_in]],
        constant Uniforms &u [[buffer(0)]],
        texture2d<float> backdropTex [[texture(0)]],
        texture2d<float> frostedTex [[texture(1)]],
        sampler backdropSampler [[sampler(0)]]
    ) {
        float2 viewSize = max(u.sizeAndRadius.xy, float2(1.0));
        float radius = u.sizeAndRadius.z;
        float scale = max(u.sizeAndRadius.w, 1.0);
        float flatTop = u.extra.w;

        float2 halfSize = viewSize * 0.5;
        float2 px = in.uv * viewSize;
        float2 local = px - halfSize;

        float dist = roundRectSDF(local, halfSize, radius, flatTop);
        float aa = max(1.0 / scale, 0.75);
        float alphaMask = 1.0 - smoothstep(-aa * 0.5, aa * 0.75, dist);
        if (alphaMask <= 0.001) {
            return float4(0.0);
        }

        // Smooth G1-continuous bevel normal (uses a minimum corner radius >= bevelWidth
        // for the interior slope so inner bevel shading never forms a 45-degree miter crease).
        float bevelWidth = min(u.opticsA.x, min(halfSize.x, halfSize.y));
        float smoothR = min(max(radius, bevelWidth * 1.05), min(halfSize.x, halfSize.y));
        float eps = max(1.5, bevelWidth * 0.12);
        float dx = roundRectSDF(local + float2(eps, 0.0), halfSize, smoothR, 0.0)
                 - roundRectSDF(local - float2(eps, 0.0), halfSize, smoothR, 0.0);
        float dy = roundRectSDF(local + float2(0.0, eps), halfSize, smoothR, 0.0)
                 - roundRectSDF(local - float2(0.0, eps), halfSize, smoothR, 0.0);
        float2 dir = normalize(float2(dx, dy) + float2(1e-6));

        float refractPull = u.opticsA.y;
        float dispersion = u.opticsA.z;
        float frostMix = u.opticsA.w;

        float bodyTintOpacity = u.opticsB.x;
        float rimIntensity = u.opticsB.y;
        float innerShading = u.opticsB.z;
        float causticIntensity = u.opticsB.w;

        float2 lightDir = normalize(u.lightAndFlags.xy + float2(1e-5));
        bool hasBackdrop = u.lightAndFlags.z > 0.5;
        bool isDark = u.lightAndFlags.w > 0.5;
        float hoverBoost = u.extra.z;

        // Top seam mask for flat-top Dynamic Island so the notch joint stays seamless.
        float topEdgeFade = (flatTop > 0.5) ? smoothstep(0.0, max(bevelWidth * 0.9, 14.0), px.y) : 1.0;

        // Curved bevel profile (bilalgursen/liquid-glass bezel model):
        // x = 0 at edge, x = 1 at inner end of curved bevel.
        float bevelDist = (flatTop > 0.5)
            ? max(dist, -px.y - bevelWidth)
            : roundRectSDF(local, halfSize, smoothR, 0.0);
        float effDist = mix(bevelDist, dist, smoothstep(-bevelWidth * 0.35, 0.0, dist));
        float x = clamp(-effDist / max(bevelWidth, 1.0), 0.0, 1.0);
        float curveTerm = (1.0 - sqrt(max(0.0, (2.0 - x) * x))) * topEdgeFade;
        float pull = refractPull * curveTerm;

        // 3D curved surface normal along the bevel for Fresnel & specular lighting.
        float bevelSlope = (1.0 - x) * topEdgeFade;
        float nz = sqrt(max(0.0, 1.0 - bevelSlope * bevelSlope * 0.92));
        float3 normal = normalize(float3(dir * bevelSlope * 0.96, nz));
        float fresnel = pow(clamp(1.0 - normal.z, 0.0, 1.0), 5.2);

        float ny = local.y / max(halfSize.y, 1.0);
        float nx = local.x / max(halfSize.x, 1.0);
        float up = clamp(-dir.y, 0.0, 1.0);
        float down = clamp(dir.y, 0.0, 1.0);
        float left = clamp(-dir.x, 0.0, 1.0);
        float right = clamp(dir.x, 0.0, 1.0);

        float lightCos = dot(dir, lightDir);
        float facing = clamp(lightCos, 0.0, 1.0);
        float away = clamp(-lightCos, 0.0, 1.0);
        float rimDir = facing * facing * 0.92 + away * away * 0.56 + 0.14;

        // Crisp 1.25pt specular rim line (skip top edge on flat-top Dynamic Island).
        float rimW = 1.25;
        float rimLine = (1.0 - smoothstep(0.0, rimW * 1.45, abs(dist + rimW * 0.95))) * topEdgeFade;

        // Inner bevel depth shading bands (from engine.ts lines 1564-1575).
        float innerBand = smoothstep(-bevelWidth * 0.24, -bevelWidth * 0.02, effDist) * topEdgeFade;
        float deepBand = smoothstep(-bevelWidth * 0.78, -bevelWidth * 0.15, effDist) * topEdgeFade;
        float hx = (effDist + bevelWidth * 0.44) / max(bevelWidth * 0.28, 1.0);
        float ring = exp(-hx * hx) * topEdgeFade;

        // Subtle chromatic prism sheen along the curved bevel rim.
        float3 prismSpectrum = float3(
            0.55 + 0.45 * sin(atan2(dir.y, dir.x) * 2.0 + 0.3),
            0.55 + 0.45 * sin(atan2(dir.y, dir.x) * 2.0 + 2.4),
            0.55 + 0.45 * sin(atan2(dir.y, dir.x) * 2.0 + 4.4)
        );
        float3 warmCaustic = mix(float3(1.0, 0.72, 0.52), float3(0.45, 0.92, 0.88), clamp(0.5 + 0.5 * nx, 0.0, 1.0));

        if (hasBackdrop) {
            // 1) Full refractive lens over Gaussian-bokeh album artwork / brand glow
            // with 7-tap spectral chromatic dispersion along the curved optical bevel.
            float2 baseUV = in.uv - (dir * pull) / viewSize;
            float2 spreadUV = (dir * (pull * dispersion)) / viewSize;
            // Blend gently toward the continuous Gaussian texture (keep rim refraction crisp).
            float frostBlend = clamp(0.45 + frostMix * 0.55 - curveTerm * 0.25, 0.20, 1.0);

            float3 glass;
            if (length(spreadUV * viewSize) >= 0.35) {
                float3 a = sampleCover(baseUV + spreadUV, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                float3 b = sampleCover(baseUV + spreadUV * 0.6667, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                float3 c = sampleCover(baseUV + spreadUV * 0.3333, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                float3 d = sampleCover(baseUV, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                float3 f = sampleCover(baseUV - spreadUV * 0.3333, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                float3 g = sampleCover(baseUV - spreadUV * 0.6667, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                float3 k = sampleCover(baseUV - spreadUV, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
                glass = float3(
                    (a.r + b.r * 0.6667 + c.r * 0.3333) * 0.5,
                    (b.g * 0.3333 + c.g * 0.6667 + d.g + f.g * 0.6667 + g.g * 0.3333) / 3.0,
                    (f.b * 0.3333 + g.b * 0.6667 + k.b) * 0.5
                );
            } else {
                glass = sampleCover(baseUV, backdropTex, frostedTex, frostBlend, backdropSampler, viewSize, u.extra.xy);
            }

            // Smoked-quartz perceptual luminance compression:
            // Pure-white album covers compress smoothly into rich dark crystal so
            // white UI labels, sliders, progress bars, and traffic lights stay razor-sharp,
            // while saturated album colors stay jewel-like and luminous.
            float rawLuma = dot(glass, float3(0.2126, 0.7152, 0.0722));
            float targetLuma = 0.055 + 0.23 * (1.0 - exp(-rawLuma * 2.15));
            float lumaScale = (rawLuma > 0.001) ? min(targetLuma / rawLuma, 1.15) : 1.0;
            glass *= lumaScale;
            float compLuma = dot(glass, float3(0.2126, 0.7152, 0.0722));
            glass = max(mix(float3(compLuma), glass, 1.38), 0.0);

            // Subtle dark crystal grounding veil + optional user tint.
            if (u.tintRGBA.a > 0.001) {
                glass = mix(glass, u.tintRGBA.rgb, u.tintRGBA.a * bodyTintOpacity);
            } else {
                glass = mix(glass, float3(0.055, 0.052, 0.072), 0.14 + bodyTintOpacity * 0.34);
            }

            // Subtle studio top dome sheen (restrained so titlebar & white labels stay crisp).
            float topRefl = (1.0 - smoothstep(-0.20, 0.58, ny)) * (1.0 - nx * 0.12) * (0.075 + 0.045 * hoverBoost);
            glass += float3(1.0, 0.98, 0.96) * topRefl;

            // Inner bevel depth shadow.
            float shadowFactor = innerBand * (up + left * 0.55 + right * 0.25 + down * 0.2) * innerShading * 0.68
                               + deepBand * left * innerShading * 0.38
                               + ring * (right * 0.55 + up * 0.38 + left * 0.32 + down * 0.22) * innerShading * 0.44;
            glass *= max(0.48, 1.0 - shadowFactor);

            // Fresnel rim light + subtle prism dispersion glint + warm caustic bounce.
            float rimGain = (rimLine * rimDir * 0.82 + fresnel * (0.45 + 0.55 * facing) * 0.58) * rimIntensity * (1.0 + 0.22 * hoverBoost);
            float3 rimColor = mix(float3(1.0), mix(prismSpectrum, warmCaustic, 0.5), causticIntensity * (0.48 + 0.52 * away));
            glass += rimColor * rimGain;
            glass += warmCaustic * (fresnel * away * causticIntensity * 0.32);

            float3 outRGB = clamp(glass, 0.0, 1.0) * alphaMask;
            return float4(outRGB, alphaMask);
        } else {
            // 2) Overlay Rim mode: transparent center over macOS WindowServer Glass,
            // adding real physical curved-bevel depth, chromatic prism rim, Fresnel glow, and pointer glint.
            float3 tintRGB = u.tintRGBA.a > 0.001
                ? u.tintRGBA.rgb
                : (isDark ? float3(0.05, 0.05, 0.07) : float3(0.98, 0.98, 1.0));
            float baseAlpha = u.tintRGBA.a > 0.001
                ? (u.tintRGBA.a * bodyTintOpacity * 0.68)
                : (bodyTintOpacity * (isDark ? 0.32 : 0.22));

            // Inner curved-bevel shading concentrates near the rim, leaving center transparent.
            float bevelAlpha = (innerBand * 0.24 + ring * 0.16) * innerShading;
            float3 shadeColor = isDark ? float3(0.0) : float3(0.10, 0.12, 0.18);

            // Specular top dome sheen.
            float topSheen = (1.0 - smoothstep(-0.25, 0.55, ny)) * (0.10 + 0.05 * hoverBoost) * (1.0 - 0.35 * x);

            // Chromatic prism edge + Fresnel specular rim + pointer-tracking studio glint.
            float rimStrength = rimLine * rimDir * 0.92 * rimIntensity * (1.0 + 0.25 * hoverBoost);
            float fresnelStrength = fresnel * (0.38 + 0.62 * facing) * 0.65 * rimIntensity;
            float prismEdge = curveTerm * (1.0 - x) * causticIntensity * (0.28 + 0.35 * hoverBoost);

            float3 rimColor = mix(
                float3(1.0),
                mix(prismSpectrum, warmCaustic, 0.42),
                causticIntensity * (0.48 + 0.52 * away)
            );
            float innerCaustic = ring * (facing * 0.32 + away * 0.24) * causticIntensity;
            // Premultiplied specular emission (avoid double-multiplying by specAlpha).
            float3 specPremul = rimColor * (rimStrength + fresnelStrength)
                              + mix(prismSpectrum, warmCaustic, 0.45) * (prismEdge + innerCaustic)
                              + float3(1.0) * topSheen;
            float specAlpha = clamp(
                rimStrength * 0.92 + fresnelStrength * 0.78 + (prismEdge + innerCaustic) * 0.65 + topSheen * 0.85,
                0.0,
                0.95
            );

            // Composite base tint + inner bevel depth + specular prism rim (premultiplied alpha).
            float3 premul = tintRGB * baseAlpha;
            float outA = baseAlpha;

            premul = shadeColor * bevelAlpha + premul * (1.0 - bevelAlpha);
            outA = bevelAlpha + outA * (1.0 - bevelAlpha);

            premul = clamp(specPremul + premul * (1.0 - specAlpha * 0.35), 0.0, 1.0);
            outA = clamp(specAlpha + outA * (1.0 - specAlpha), 0.0, 1.0);

            return float4(premul * alphaMask, outA * alphaMask);
        }
    }
    """
}

// MARK: - NSViewRepresentable & On-Demand Metal Rendering

private struct PrismGlassMetalRepresentable: NSViewRepresentable {
    let mode: PrismGlassSurface.Mode
    let cornerRadius: CGFloat
    let optics: PrismGlassOptics
    let tint: Color?
    let artwork: Artwork?
    let isDark: Bool
    let flatTopCorners: Bool

    func makeNSView(context: Context) -> PrismGlassMetalNSView {
        let view = PrismGlassMetalNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: PrismGlassMetalNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: PrismGlassMetalNSView) {
        let tintRGBA: SIMD4<Float>
        if let tint {
            let resolved = NSColor(tint).usingColorSpace(.sRGB) ?? .white
            tintRGBA = SIMD4<Float>(
                Float(resolved.redComponent),
                Float(resolved.greenComponent),
                Float(resolved.blueComponent),
                Float(resolved.alphaComponent)
            )
        } else {
            tintRGBA = .zero
        }
        view.apply(
            mode: mode,
            cornerRadius: cornerRadius,
            optics: optics,
            tintRGBA: tintRGBA,
            artwork: artwork,
            isDark: isDark,
            flatTopCorners: flatTopCorners
        )
    }
}

@MainActor
private final class PrismGlassMetalNSView: NSView {
    private let metalLayer = CAMetalLayer()
    private var mode: PrismGlassSurface.Mode = .overlayRim
    private var cornerRadius: CGFloat = 20
    private var optics = PrismGlassOptics(0.25)
    private var tintRGBA: SIMD4<Float> = .zero
    private var artwork: Artwork?
    private var isDark = true
    private var flatTopCorners = false

    // Default studio light from upper-left (-0.65, -0.76); smoothly leans toward cursor on hover.
    private let restLight = SIMD2<Float>(-0.65, -0.76)
    private var currentLight = SIMD2<Float>(-0.65, -0.76)
    private var targetLight = SIMD2<Float>(-0.65, -0.76)
    private var currentHover: Float = 0
    private var targetHover: Float = 0

    private var animationTimer: Timer?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        metalLayer.device = PrismGlassMetalPipeline.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = false
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.presentsWithTransaction = false
        metalLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer = metalLayer
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        metalLayer.frame = bounds
        syncDrawableSize()
        renderNow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        animationTimer?.invalidate()
    }

    /// Never intercept mouse clicks, drags, or scroll wheels from lyrics and controls above.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateLightTarget(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        targetHover = 1
        updateLightTarget(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        targetHover = 0
        targetLight = restLight
        startSpringAnimationIfNeeded()
    }

    private func updateLightTarget(for event: NSEvent) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let loc = convert(event.locationInWindow, from: nil)
        // Convert AppKit bottom-left Y into top-left normalized direction.
        let nx = Float((loc.x / bounds.width) * 2.0 - 1.0)
        let ny = Float(((bounds.height - loc.y) / bounds.height) * 2.0 - 1.0)
        let dir = SIMD2<Float>(nx, ny)
        let len = hypot(dir.x, dir.y)
        let aimed = len > 0.05 ? (dir / len) : restLight
        // Blend 45% toward pointer so studio lighting stays tasteful and never flips harshly.
        let blended = restLight * 0.55 + aimed * 0.45
        let bLen = max(hypot(blended.x, blended.y), 0.001)
        targetLight = blended / bLen
        targetHover = 1
        startSpringAnimationIfNeeded()
    }

    private func startSpringAnimationIfNeeded() {
        guard animationTimer == nil else { return }
        animationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stepAnimation()
            }
        }
    }

    private func stepAnimation() {
        let k: Float = 0.18
        currentLight += (targetLight - currentLight) * k
        currentHover += (targetHover - currentHover) * k
        let settled = hypot(targetLight.x - currentLight.x, targetLight.y - currentLight.y) < 0.003
            && abs(targetHover - currentHover) < 0.005
        if settled {
            currentLight = targetLight
            currentHover = targetHover
            animationTimer?.invalidate()
            animationTimer = nil
        }
        renderNow()
    }

    func apply(
        mode: PrismGlassSurface.Mode,
        cornerRadius: CGFloat,
        optics: PrismGlassOptics,
        tintRGBA: SIMD4<Float>,
        artwork: Artwork?,
        isDark: Bool,
        flatTopCorners: Bool
    ) {
        let artworkChanged = self.artwork?.image !== artwork?.image
        let changed = self.mode != mode
            || abs(self.cornerRadius - cornerRadius) > 0.1
            || self.optics != optics
            || self.tintRGBA != tintRGBA
            || artworkChanged
            || self.isDark != isDark
            || self.flatTopCorners != flatTopCorners

        self.mode = mode
        self.cornerRadius = cornerRadius
        self.optics = optics
        self.tintRGBA = tintRGBA
        self.artwork = artwork
        self.isDark = isDark
        self.flatTopCorners = flatTopCorners

        if changed {
            renderNow()
        }
    }

    override func layout() {
        super.layout()
        syncDrawableSize()
        renderNow()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncDrawableSize()
        renderNow()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableSize()
        renderNow()
    }

    private func syncDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let pixelW = max(1, (bounds.width * scale).rounded())
        let pixelH = max(1, (bounds.height * scale).rounded())
        let targetSize = CGSize(width: pixelW, height: pixelH)
        if metalLayer.drawableSize != targetSize {
            metalLayer.drawableSize = targetSize
        }
    }

    private func renderNow() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        syncDrawableSize()
        let pipeline = PrismGlassMetalPipeline.shared
        guard let queue = pipeline.commandQueue,
              let state = pipeline.pipelineState,
              let sampler = pipeline.samplerState,
              let fallback = pipeline.fallbackTexture,
              let drawable = metalLayer.nextDrawable(),
              let commandBuffer = queue.makeCommandBuffer() else {
            return
        }

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = drawable.texture
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].storeAction = .store
        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDesc) else {
            return
        }

        let scale = Float(metalLayer.contentsScale)
        let texBundle = mode == .refractiveBackdrop ? pipeline.textures(for: artwork) : nil
        let boundSharp = texBundle?.sharp ?? fallback
        let boundFrosted = texBundle?.frosted ?? fallback
        let texSize = texBundle?.size ?? CGSize(width: 1, height: 1)

        var uniforms = PrismGlassUniforms(
            sizeAndRadius: SIMD4<Float>(
                Float(bounds.width),
                Float(bounds.height),
                Float(cornerRadius),
                scale
            ),
            opticsA: SIMD4<Float>(
                Float(optics.bevelWidth),
                Float(optics.refractionPull),
                Float(optics.dispersion),
                Float(optics.frostMix)
            ),
            opticsB: SIMD4<Float>(
                Float(optics.bodyTintOpacity),
                Float(optics.rimIntensity),
                Float(optics.innerShading),
                Float(optics.causticIntensity)
            ),
            lightAndFlags: SIMD4<Float>(
                currentLight.x,
                currentLight.y,
                mode == .refractiveBackdrop ? 1.0 : 0.0,
                isDark ? 1.0 : 0.0
            ),
            tintRGBA: tintRGBA,
            extra: SIMD4<Float>(
                Float(texSize.width),
                Float(texSize.height),
                currentHover,
                flatTopCorners ? 1.0 : 0.0
            )
        )

        encoder.setRenderPipelineState(state)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PrismGlassUniforms>.stride, index: 0)
        encoder.setFragmentTexture(boundSharp, index: 0)
        encoder.setFragmentTexture(boundFrosted, index: 1)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
