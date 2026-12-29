import AppKit
import SwiftClashCore
import SwiftUI

enum SCTheme {
    static let cardRadius: CGFloat = 12
    static let innerRadius: CGFloat = 9
    static let controlRadius: CGFloat = 7

    static var cardSurface: Color {
        Color(nsColor: .controlBackgroundColor).opacity(0.65)
    }

    static var subtleSurface: Color {
        Color.primary.opacity(0.045)
    }

    static var elevatedSurface: Color {
        Color(nsColor: .controlBackgroundColor).opacity(0.92)
    }

    static var hairline: Color {
        Color.primary.opacity(0.09)
    }

    static var accentHairline: Color {
        Color.accentColor.opacity(0.45)
    }

    static var accentTint: Color {
        Color.accentColor.opacity(0.13)
    }

    static var uploadColor: Color {
        Color.cyan
    }

    static var downloadColor: Color {
        Color.green
    }
}

struct SCBadgePill: View {
    let text: String
    var color: Color = .secondary
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(filled ? Color.white : color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(Capsule().fill(filled ? color : color.opacity(0.14)))
    }
}

struct SCSearchField: View {
    let placeholder: String
    @Binding var text: String
    var maxWidth: CGFloat? = 260
    var focus: FocusState<Bool>.Binding? = nil
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            inputField
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(RoundedRectangle(cornerRadius: SCTheme.controlRadius).fill(SCTheme.subtleSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.controlRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
        .frame(maxWidth: maxWidth)
    }

    @ViewBuilder
    private var inputField: some View {
        let base = TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .onSubmit {
                onSubmit?()
            }
        if let focus {
            base.focused(focus)
        } else {
            base
        }
    }
}

struct TrafficSparklineView: View {
    let samples: [MihomoTraffic]

    var body: some View {
        Canvas { context, size in
            guard samples.count >= 2 else { return }
            let maxVal = max(1024, samples.map { max($0.up, $0.down) }.max() ?? 1024)
            let stepX = size.width / CGFloat(max(1, samples.count - 1))

            func drawSeries(_ values: [Int64], color: Color, fill: Bool) {
                var line = Path()
                for (index, val) in values.enumerated() {
                    let x = CGFloat(index) * stepX
                    let ratio = min(1.0, Double(max(0, val)) / Double(maxVal))
                    let y = size.height - CGFloat(ratio) * (size.height - 2) - 1
                    if index == 0 {
                        line.move(to: CGPoint(x: x, y: y))
                    } else {
                        line.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                if fill {
                    var area = line
                    area.addLine(to: CGPoint(x: CGFloat(values.count - 1) * stepX, y: size.height))
                    area.addLine(to: CGPoint(x: 0, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .color(color.opacity(0.14)))
                }
                context.stroke(line, with: .color(color.opacity(0.85)), lineWidth: 1.4)
            }

            drawSeries(samples.map(\.down), color: SCTheme.downloadColor, fill: true)
            drawSeries(samples.map(\.up), color: SCTheme.uploadColor, fill: false)
        }
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(SCTheme.subtleSurface))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SCTheme.hairline, lineWidth: 0.6))
    }
}

struct AppBrandIconView: View {
    var size: CGFloat = 26

    var body: some View {
        if let image = NSApp.applicationIconImage {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "bolt.shield.fill")
                .font(.system(size: size * 0.72))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
        }
    }
}
