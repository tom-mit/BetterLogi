import SwiftUI

/// Native, 100% local vector illustration of a left-facing Mouse
/// side profile (graphite):
/// - Nose and MagSpeed scroll wheel on the **left** (front)
/// - Rear on the **right** (back)
/// - **Forward (Button 5)** front/left, **Back (Button 4)** rear/right
struct MouseDiagramView: View {
    let isRemappingEnabled: Bool
    let backSummary: String
    let forwardSummary: String
    let pressedButtons: Set<SideButton>
    let highlightedButton: SideButton?
    let onSelectButton: (SideButton) -> Void

    var body: some View {
        HStack(spacing: 26) {
            mouseIllustration
                .frame(width: 292, height: 158)
                .opacity(isRemappingEnabled ? 1.0 : 0.72)

            VStack(alignment: .leading, spacing: 11) {
                Label("Live-Button-Tester", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                if isRemappingEnabled {
                    Text("Drücke die seitlichen Vor- oder Zurück-Tasten deiner Maus, um die Erkennung direkt zu testen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "pause.circle.fill")
                            .foregroundStyle(.orange)
                        Text("Remapping pausiert – zum Testen aktivieren")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.orange.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    statusChip(
                        button: .forward,
                        label: forwardSummary,
                        isPressed: isRemappingEnabled && pressedButtons.contains(.forward)
                    )
                    statusChip(
                        button: .back,
                        label: backSummary,
                        isPressed: isRemappingEnabled && pressedButtons.contains(.back)
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.quaternary.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.separator.opacity(0.5), lineWidth: 1)
        )
    }

    private var mouseIllustration: some View {
        GeometryReader { _ in
            let w: CGFloat = 272
            let h: CGFloat = 112
            let originX: CGFloat = 10
            let originY: CGFloat = 22

            ZStack(alignment: .topLeading) {
                // Ground shadow directly beneath the flat base
                Ellipse()
                    .fill(.black.opacity(0.18))
                    .frame(width: 224, height: 11)
                    .offset(x: originX + 18, y: originY + h * 0.87)
                    .blur(radius: 4)

                // Mouse body layered behind the side buttons and scroll wheel
                ZStack(alignment: .topLeading) {
                    // 1. Metallic MagSpeed scroll wheel recessed behind front-left slope
                    magSpeedWheel
                        .frame(width: 40, height: 40)
                        .offset(x: w * 0.142, y: h * 0.30)

                    // 2. Flat mode-shift button behind the scroll wheel
                    modeShiftButtonShape
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.42), Color(white: 0.24)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: w, height: h)

                    // 3. Main silhouette (matte graphite upper shell)
                    MouseSilhouette()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.31, green: 0.32, blue: 0.34),
                                    Color(red: 0.20, green: 0.21, blue: 0.23),
                                    Color(red: 0.13, green: 0.14, blue: 0.155),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: w, height: h)

                    // 4. Sculpted thumb flank with curved grip grooves
                    Canvas { context, size in
                        // Subtle upper seam between top shell and thumb flank
                        var seam = Path()
                        seam.move(to: CGPoint(x: size.width * 0.08, y: size.height * 0.67))
                        seam.addCurve(
                            to: CGPoint(x: size.width * 0.89, y: size.height * 0.34),
                            control1: CGPoint(x: size.width * 0.30, y: size.height * 0.36),
                            control2: CGPoint(x: size.width * 0.64, y: size.height * 0.23)
                        )
                        context.stroke(
                            seam,
                            with: .color(Color.black.opacity(0.62)),
                            lineWidth: 2.0
                        )

                        var seamHighlight = Path()
                        seamHighlight.move(to: CGPoint(x: size.width * 0.09, y: size.height * 0.685))
                        seamHighlight.addCurve(
                            to: CGPoint(x: size.width * 0.89, y: size.height * 0.355),
                            control1: CGPoint(x: size.width * 0.30, y: size.height * 0.375),
                            control2: CGPoint(x: size.width * 0.64, y: size.height * 0.245)
                        )
                        context.stroke(
                            seamHighlight,
                            with: .color(Color.white.opacity(0.10)),
                            lineWidth: 0.8
                        )

                        // Six curved silicone grip grooves
                        for i in 0..<6 {
                            let fi = CGFloat(i)
                            let startY = size.height * (0.49 + fi * 0.048)
                            let dipY = size.height * (0.61 + fi * 0.046)
                            let endY = size.height * (0.37 + fi * 0.068)
                            var groove = Path()
                            groove.move(to: CGPoint(x: size.width * (0.19 - fi * 0.012), y: size.height * (0.69 + fi * 0.015)))
                            groove.addCurve(
                                to: CGPoint(x: size.width * (0.87 - fi * 0.018), y: endY),
                                control1: CGPoint(x: size.width * 0.44, y: dipY + (startY - dipY) * 0.08),
                                control2: CGPoint(x: size.width * 0.72, y: size.height * (0.58 + fi * 0.025))
                            )
                            context.stroke(
                                groove,
                                with: .color(Color.black.opacity(0.42 - Double(fi) * 0.03)),
                                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                            )
                            context.stroke(
                                groove.offsetBy(dx: 0, dy: 1.1),
                                with: .color(Color.white.opacity(0.08 - Double(fi) * 0.008)),
                                style: StrokeStyle(lineWidth: 0.7, lineCap: .round)
                            )
                        }

                        // Subtle lower base lip / bevel
                        var lip = Path()
                        lip.move(to: CGPoint(x: size.width * 0.06, y: size.height * 0.83))
                        lip.addCurve(
                            to: CGPoint(x: size.width * 0.94, y: size.height * 0.48),
                            control1: CGPoint(x: size.width * 0.36, y: size.height * 0.86),
                            control2: CGPoint(x: size.width * 0.86, y: size.height * 0.84)
                        )
                        context.stroke(
                            lip,
                            with: .color(Color.white.opacity(0.06)),
                            lineWidth: 1.0
                        )
                    }
                    .frame(width: w, height: h)
                    .clipShape(MouseSilhouette())

                    // 5. Subtle rim highlight along the silhouette
                    MouseSilhouette()
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.24), Color.white.opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1.1
                        )
                        .frame(width: w, height: h)

                    // 6. Front side button (LEFT): Forward (Button 5)
                    sideButtonOverlay(button: .forward, shape: MouseForwardButtonShape(), frameWidth: w, frameHeight: h)

                    // 7. Rear side button (RIGHT): Back (Button 4)
                    sideButtonOverlay(button: .back, shape: MouseBackButtonShape(), frameWidth: w, frameHeight: h)
                }
                .frame(width: w, height: h)
                .offset(x: originX, y: originY)

                // Callout leader lines and labels
                calloutOverlay(originX: originX, originY: originY, w: w, h: h)
            }
        }
    }

    private var magSpeedWheel: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(white: 0.78),
                            Color(white: 0.56),
                            Color(white: 0.30),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Circle()
                .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)

            // Subtle metallic knurling
            ForEach(0..<12, id: \.self) { index in
                Rectangle()
                    .fill(Color.black.opacity(0.20))
                    .frame(width: 1, height: 5)
                    .offset(y: -17)
                    .rotationEffect(.degrees(Double(index) * 30))
            }
        }
    }

    private var modeShiftButtonShape: Path {
        Path { p in
            p.move(to: CGPoint(x: 272 * 0.315, y: 112 * 0.255))
            p.addCurve(
                to: CGPoint(x: 272 * 0.415, y: 112 * 0.195),
                control1: CGPoint(x: 272 * 0.328, y: 112 * 0.21),
                control2: CGPoint(x: 272 * 0.398, y: 112 * 0.185)
            )
            p.addLine(to: CGPoint(x: 272 * 0.415, y: 112 * 0.26))
            p.addLine(to: CGPoint(x: 272 * 0.315, y: 112 * 0.29))
            p.closeSubpath()
        }
    }

    private func sideButtonOverlay<S: Shape>(
        button: SideButton,
        shape: S,
        frameWidth: CGFloat,
        frameHeight: CGFloat
    ) -> some View {
        let isPressed = isRemappingEnabled && pressedButtons.contains(button)
        let isHighlighted = highlightedButton == button

        return Button {
            onSelectButton(button)
        } label: {
            ZStack {
                if isPressed {
                    shape
                        .fill(Color.accentColor.opacity(0.45))
                        .blur(radius: 5)
                }

                shape
                    .fill(
                        isPressed
                            ? Color.accentColor
                            : (isHighlighted ? Color.accentColor.opacity(0.80) : Color(red: 0.16, green: 0.17, blue: 0.185))
                    )
                    .overlay(
                        shape.stroke(
                            isPressed || isHighlighted
                                ? Color.white.opacity(0.95)
                                : Color.black.opacity(0.75),
                            lineWidth: isPressed ? 1.8 : 1.1
                        )
                    )
                    .overlay(
                        shape
                            .stroke(Color.white.opacity(isPressed ? 0.55 : 0.16), lineWidth: 0.6)
                            .offset(y: -0.6)
                            .clipShape(shape)
                    )
            }
            .frame(width: frameWidth, height: frameHeight)
            .contentShape(shape)
            .animation(.easeOut(duration: 0.10), value: isPressed)
            .animation(.easeInOut(duration: 0.14), value: isHighlighted)
        }
        .buttonStyle(.plain)
        .help("\(button.displayName) (\(button.shortBadge)) bearbeiten")
    }

    private func calloutOverlay(originX: CGFloat, originY: CGFloat, w: CGFloat, h: CGFloat) -> some View {
        let fwdPressed = isRemappingEnabled && pressedButtons.contains(.forward)
        let backPressed = isRemappingEnabled && pressedButtons.contains(.back)

        return ZStack(alignment: .topLeading) {
            // Fine leader lines pointing to the unambiguous button labels
            Canvas { context, _ in
                var fwdLine = Path()
                fwdLine.move(to: CGPoint(x: originX + w * 0.455, y: originY + h * 0.37))
                fwdLine.addLine(to: CGPoint(x: originX + w * 0.43, y: originY + 2))
                fwdLine.addLine(to: CGPoint(x: originX + w * 0.37, y: originY + 2))
                context.stroke(
                    fwdLine,
                    with: .color(fwdPressed ? Color.accentColor : Color.secondary.opacity(0.55)),
                    lineWidth: fwdPressed ? 1.5 : 1.0
                )

                var backLine = Path()
                backLine.move(to: CGPoint(x: originX + w * 0.60, y: originY + h * 0.32))
                backLine.addLine(to: CGPoint(x: originX + w * 0.63, y: originY + 2))
                backLine.addLine(to: CGPoint(x: originX + w * 0.69, y: originY + 2))
                context.stroke(
                    backLine,
                    with: .color(backPressed ? Color.accentColor : Color.secondary.opacity(0.55)),
                    lineWidth: backPressed ? 1.5 : 1.0
                )
            }

            // Left label: Forward (Button 5)
            VStack(alignment: .trailing, spacing: 0) {
                Text("Vorwärts")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(fwdPressed ? Color.accentColor : .primary)
                Text("Button 5")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 82, alignment: .trailing)
            .offset(x: originX + w * 0.05, y: originY - 12)

            // Right label: Back (Button 4)
            VStack(alignment: .leading, spacing: 0) {
                Text("Zurück")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(backPressed ? Color.accentColor : .primary)
                Text("Button 4")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 82, alignment: .leading)
            .offset(x: originX + w * 0.70, y: originY - 12)
        }
    }

    private func statusChip(button: SideButton, label: String, isPressed: Bool) -> some View {
        Button {
            onSelectButton(button)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(isPressed ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 8, height: 8)
                Text(button.displayName)
                    .font(.caption.weight(.semibold))
                    .frame(width: 58, alignment: .leading)
                Text(label)
                    .font(.caption.monospaced())
                    .foregroundStyle(isPressed ? Color.accentColor : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isPressed {
                    Text("Gedrückt")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isPressed ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isPressed ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// Left-side silhouette of a Mouse (nose left, rear right).
private nonisolated struct MouseSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()

        // Flat base edge (left to right)
        p.move(to: CGPoint(x: w * 0.085, y: h * 0.875))
        p.addLine(to: CGPoint(x: w * 0.805, y: h * 0.875))

        // Curved rear edge rising to the rounded tail
        p.addCurve(
            to: CGPoint(x: w * 0.962, y: h * 0.445),
            control1: CGPoint(x: w * 0.88, y: h * 0.87),
            control2: CGPoint(x: w * 0.935, y: h * 0.64)
        )

        // Upper spine curve to the apex (approx. x = 0.61)
        p.addCurve(
            to: CGPoint(x: w * 0.60, y: h * 0.145),
            control1: CGPoint(x: w * 0.91, y: h * 0.25),
            control2: CGPoint(x: w * 0.76, y: h * 0.145)
        )

        // Gentle downward slope toward the shell ahead of the wheel
        p.addCurve(
            to: CGPoint(x: w * 0.16, y: h * 0.44),
            control1: CGPoint(x: w * 0.40, y: h * 0.145),
            control2: CGPoint(x: w * 0.24, y: h * 0.29)
        )

        // Low front nose edge on the far left
        p.addCurve(
            to: CGPoint(x: w * 0.042, y: h * 0.655),
            control1: CGPoint(x: w * 0.11, y: h * 0.52),
            control2: CGPoint(x: w * 0.06, y: h * 0.59)
        )

        // Nose tip curve down to the flat base
        p.addCurve(
            to: CGPoint(x: w * 0.085, y: h * 0.875),
            control1: CGPoint(x: w * 0.025, y: h * 0.72),
            control2: CGPoint(x: w * 0.055, y: h * 0.865)
        )

        p.closeSubpath()
        return p
    }
}

/// Front side button (left, toward scroll wheel) = Forward (Button 5).
private nonisolated struct MouseForwardButtonShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()

        p.move(to: CGPoint(x: w * 0.398, y: h * 0.388))
        p.addCurve(
            to: CGPoint(x: w * 0.530, y: h * 0.312),
            control1: CGPoint(x: w * 0.435, y: h * 0.352),
            control2: CGPoint(x: w * 0.482, y: h * 0.328)
        )
        p.addLine(to: CGPoint(x: w * 0.530, y: h * 0.382))
        p.addCurve(
            to: CGPoint(x: w * 0.422, y: h * 0.440),
            control1: CGPoint(x: w * 0.485, y: h * 0.398),
            control2: CGPoint(x: w * 0.445, y: h * 0.434)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.398, y: h * 0.388),
            control1: CGPoint(x: w * 0.402, y: h * 0.438),
            control2: CGPoint(x: w * 0.395, y: h * 0.410)
        )
        p.closeSubpath()
        return p
    }
}

/// Rear side button (right, toward tail) = Back (Button 4).
private nonisolated struct MouseBackButtonShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()

        p.move(to: CGPoint(x: w * 0.539, y: h * 0.309))
        p.addCurve(
            to: CGPoint(x: w * 0.668, y: h * 0.285),
            control1: CGPoint(x: w * 0.582, y: h * 0.294),
            control2: CGPoint(x: w * 0.630, y: h * 0.286)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.642, y: h * 0.354),
            control1: CGPoint(x: w * 0.672, y: h * 0.312),
            control2: CGPoint(x: w * 0.662, y: h * 0.345)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.539, y: h * 0.379),
            control1: CGPoint(x: w * 0.606, y: h * 0.365),
            control2: CGPoint(x: w * 0.572, y: h * 0.373)
        )
        p.closeSubpath()
        return p
    }
}
