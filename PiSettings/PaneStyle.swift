// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// A white symbol on a coloured tile, as System Settings has them.
struct IconTile: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.58, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// The card at the top of a pane: what it is, and what it is for.
struct PaneHeader: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String

    var body: some View {
        Section {
            VStack(spacing: 6) {
                IconTile(symbol: symbol, color: color, size: 48).padding(.bottom, 6)
                Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }
}

/// A row that leads somewhere.
struct LinkRow: View {
    var symbol: String
    var color: Color
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, color: color, size: 23)
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.callout.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Opens System Settings"))
    }
}
