import SwiftUI

struct HistoryBoardSurface: View {
    private let frame = RoundedRectangle(cornerRadius: 19, style: .continuous)
    private let inset = RoundedRectangle(cornerRadius: 15, style: .continuous)

    var body: some View {
        ZStack {
            frame.fill(
                LinearGradient(
                    colors: [Color(red: 0.29, green: 0.34, blue: 0.39), Color(white: 0.08), Color(white: 0.16)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .shadow(color: .black.opacity(0.52), radius: 9, x: 0, y: 5)
            panel.padding(5)
        }
        .overlay {
            frame.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.32), .black.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.75
            )
        }
        .overlay { fasteners }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var panel: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.12, green: 0.16, blue: 0.21), Color(red: 0.044, green: 0.061, blue: 0.083)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.36, green: 0.55, blue: 0.72).opacity(0.29), .clear],
                center: UnitPoint(x: 0.23, y: 0), startRadius: 12, endRadius: 500
            )
            perforations
        }
        .clipShape(inset)
        .overlay {
            inset.strokeBorder(
                LinearGradient(colors: [.black.opacity(0.85), WindowGlass.highlight.opacity(0.26)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.25
            )
        }
    }

    private var perforations: some View {
        Canvas(rendersAsynchronously: true) { context, size in
            let pitch: CGFloat = 16
            let columns = Int(size.width / pitch)
            let rows = Int(size.height / pitch)
            let left = (size.width - CGFloat(columns) * pitch) / 2 + pitch / 2
            let top = (size.height - CGFloat(rows) * pitch) / 2 + pitch / 2
            var holes = Path()
            var registrationMarks = Path()

            for row in 0..<rows {
                for column in 0..<columns {
                    let x = left + CGFloat(column) * pitch
                    let y = top + CGFloat(row) * pitch
                    if row.isMultiple(of: 6) && column.isMultiple(of: 6) {
                        registrationMarks.move(to: CGPoint(x: x - 2.8, y: y))
                        registrationMarks.addLine(to: CGPoint(x: x + 2.8, y: y))
                        registrationMarks.move(to: CGPoint(x: x, y: y - 2.8))
                        registrationMarks.addLine(to: CGPoint(x: x, y: y + 2.8))
                    } else {
                        holes.addEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                    }
                }
            }

            context.fill(holes, with: .color(.black.opacity(0.53)))
            context.stroke(registrationMarks, with: .color(.white.opacity(0.11)), lineWidth: 0.6)
        }
    }

    private var fasteners: some View {
        VStack {
            HStack {
                fastener(angle: 29)
                Spacer(minLength: 0)
                fastener(angle: -19)
            }
            Spacer(minLength: 0)
            HStack {
                fastener(angle: -35)
                Spacer(minLength: 0)
                fastener(angle: 14)
            }
        }
        .padding(10)
    }

    private func fastener(angle: Double) -> some View {
        Circle()
            .fill(
                LinearGradient(colors: [Color(white: 0.62), Color(white: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .overlay { Circle().strokeBorder(.black.opacity(0.69), lineWidth: 0.9) }
            .overlay {
                Capsule().fill(.black.opacity(0.8))
                    .frame(width: 5, height: 1.4)
                    .rotationEffect(.degrees(angle))
            }
            .frame(width: 11, height: 11)
    }
}
