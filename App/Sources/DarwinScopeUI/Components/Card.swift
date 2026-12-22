import SwiftUI

struct Card<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryInk)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.surface, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(0.1)) }
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var note: String?
    var symbol: String?
    var symbolColor: Color = Theme.secondaryInk

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).foregroundStyle(Theme.secondaryInk)
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(symbolColor) }
                Text(value).foregroundStyle(Theme.ink)
            }
            .font(.title2.weight(.semibold))
            Text(note ?? " ").font(.caption).foregroundStyle(Theme.secondaryInk)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(0.1)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue([value, note].compactMap(\.self).joined(separator: ", "))
    }
}
