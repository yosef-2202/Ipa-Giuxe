import SwiftUI

enum AppTheme {
    static let shopee = Color(red: 238/255, green: 77/255, blue: 45/255)
    static let shopeeLight = Color(red: 255/255, green: 115/255, blue: 55/255)
    static let shopeeGradient = LinearGradient(
        colors: [shopee, shopeeLight],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let pri = Color(red: 37/255, green: 99/255, blue: 235/255)
    static let priLight = Color(red: 56/255, green: 189/255, blue: 248/255)
    static let ok = Color(red: 16/255, green: 185/255, blue: 129/255)
    static let warn = Color(red: 245/255, green: 158/255, blue: 11/255)
    static let err = Color(red: 244/255, green: 63/255, blue: 94/255)
    static let pur = Color(red: 124/255, green: 58/255, blue: 237/255)

    static func bg(_ dark: Bool) -> Color {
        dark ? Color(red: 11/255, green: 17/255, blue: 30/255) : Color(red: 244/255, green: 246/255, blue: 250/255)
    }

    static func surface(_ dark: Bool) -> Color {
        dark ? Color(red: 19/255, green: 28/255, blue: 46/255) : .white
    }

    static func sub(_ dark: Bool) -> Color {
        dark ? Color(red: 26/255, green: 37/255, blue: 59/255) : Color(red: 241/255, green: 245/255, blue: 249/255)
    }

    static func border(_ dark: Bool) -> Color {
        dark ? Color(red: 36/255, green: 51/255, blue: 79/255) : Color(red: 226/255, green: 232/255, blue: 240/255)
    }

    static func text(_ dark: Bool) -> Color {
        dark ? Color(red: 241/255, green: 245/255, blue: 249/255) : Color(red: 15/255, green: 23/255, blue: 42/255)
    }

    static func muted(_ dark: Bool) -> Color {
        dark ? Color(red: 148/255, green: 163/255, blue: 184/255) : Color(red: 100/255, green: 116/255, blue: 139/255)
    }
}

struct SurfaceCard<Content: View>: View {
    let dark: Bool
    var accent: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface(dark))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(accent ?? AppTheme.border(dark), lineWidth: accent == nil ? 1 : 1.4)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct SoftBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(color.opacity(0.16))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .lineLimit(1)
    }
}

struct MetricTile: View {
    let dark: Bool
    let label: String
    let value: String
    var valueColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(AppTheme.muted(dark))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 14.5, weight: .heavy))
                .foregroundColor(valueColor ?? AppTheme.text(dark))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.sub(dark))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border(dark), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct StatusDotPill: View {
    let dark: Bool
    let text: String
    let dotColor: Color
    var action: (() -> Void)? = nil

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                Text(text)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.text(dark))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(AppTheme.sub(dark))
            .overlay(Capsule().stroke(AppTheme.border(dark), lineWidth: 1))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
