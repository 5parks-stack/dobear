import AppKit
import DoBearAI
import DoBearCore
import SwiftUI

func signatureFont(size: CGFloat) -> Font {
    for name in ["SnellRoundhand", "BradleyHandITCTT-Bold"] {
        if let font = NSFont(name: name, size: size) { return Font(font) }
    }
    return .system(size: size, design: .serif).italic()
}

// ManifestoView lives in ManifestoView.swift.

/// The Goals-tab manifesto card: one complete sentence from the manifesto, the signature, and Read.
struct ManifestoCard: View {
    let manifesto: Manifesto
    var onRead: () -> Void
    private typealias L = Theme.Letter

    var body: some View {
        let line = ManifestoWriter.cardLine(manifesto)
        let written = !manifesto.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Button(action: onRead) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Season letter").font(.system(size: 13, weight: .semibold)).foregroundStyle(L.label)
                if !manifesto.title.isEmpty {
                    Text(manifesto.title).font(.system(size: 19, weight: .bold)).tracking(-0.4).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                }
                Text(line.map { "“\($0)”" } ?? (written ? "Read what you promised yourself this season." : "Write what this season is for."))
                    .font(.system(size: 15)).lineSpacing(4).foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, manifesto.title.isEmpty ? 10 : 8)
                Rectangle().fill(L.cardRule).frame(height: 1).padding(.top, 18)
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 6) {
                        if manifesto.isSigned { SignatureMark(manifesto: manifesto) }
                        Text(manifesto.signedAt.map { "Signed " + TimeFormat.date($0) } ?? "Not signed yet")
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Text(manifesto.isSigned ? "Read" : written ? "Read and sign" : "Write it")
                        Image(systemName: "chevron.right").font(Theme.Font.chevron)
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(L.label)
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(L.card, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous).strokeBorder(L.cardEdge))
        }
        .buttonStyle(CardButtonStyle(radius: Theme.Radius.sheet))
    }
}

/// Compact signed manifesto (season recap): the title, the lead and the letter as paragraphs, then the signature.
struct SignedPaper: View {
    let manifesto: Manifesto
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(manifesto.title).font(.system(size: 28, weight: .bold)).tracking(-0.6)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let lead = manifesto.lead, !lead.isEmpty {
                        Text(lead).font(.system(size: 17, weight: .medium)).lineSpacing(5)
                    }
                    ForEach(Array(ManifestoWriter.paragraphs(manifesto.body).enumerated()), id: \.offset) {
                        Text($0.element).font(.system(size: 15)).lineSpacing(6).opacity(0.88)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(maxHeight: 210)
            Divider()
            HStack(alignment: .lastTextBaseline) {
                SignatureMark(manifesto: manifesto, ink: .primary, height: 48, typedSize: 36)
                Spacer()
                if let date = manifesto.signedAt { Text("Signed \(TimeFormat.longDate(date, year: true))").font(.caption) }
            }
        }
    }
}
