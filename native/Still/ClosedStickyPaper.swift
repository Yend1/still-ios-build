import SwiftUI
import UIKit

/// The cover's paper and tape are display-only. The editor underneath still
/// receives the Pencil directly and the stationery never becomes notebook ink.
struct ClosedStickyPaper<Content: View>: View {
    let color: String
    let miniature: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let corner = min(size.width, size.height) * (miniature ? 0.10 : 0.085)
            let sheet = StickySheetEdge(lift: corner)
            let paper = Color(hex: color)
            ZStack {
                sheet.fill(paper)
                    .shadow(color: Color.brown.opacity(0.21), radius: miniature ? 2 : 5, x: 1, y: miniature ? 3 : 6)
                    .shadow(color: .black.opacity(0.12), radius: 0.7, x: 0, y: 0.8)
                    .allowsHitTesting(false)
                content()
                    .frame(width: size.width, height: size.height)
                    .clipShape(sheet)
                ZStack(alignment: .bottomTrailing) {
                    Image("StickyPaperGrain")
                        .resizable(resizingMode: .tile)
                        .opacity(miniature ? 0.21 : 0.29)
                        .blendMode(.multiply)
                    LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.025)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    StickyCornerCurl()
                        .fill(LinearGradient(stops: [
                            .init(color: .black.opacity(0.12), location: 0),
                            .init(color: paper, location: 0.30),
                            .init(color: .white.opacity(0.54), location: 0.66),
                            .init(color: .white.opacity(0.09), location: 1)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: corner, height: corner)
                }
                .clipShape(sheet)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                let tapeWidth = min(size.width * (miniature ? 0.36 : 0.37), miniature ? 52 : 144)
                let tapeHeight = max(5, tapeWidth * 0.18)
                StickyTapeEdge().fill(Color(red: 0.96, green: 0.91, blue: 0.77).opacity(0.70))
                    .overlay {
                        Image("StickyPaperGrain").resizable(resizingMode: .tile)
                            .opacity(0.22).blendMode(.multiply).clipShape(StickyTapeEdge())
                    }
                    .overlay { StickyTapeEdge().stroke(Color.white.opacity(0.45), lineWidth: 0.55) }
                    .frame(width: tapeWidth, height: tapeHeight)
                    .rotationEffect(.degrees(miniature ? -1.4 : -0.8))
                    .offset(y: -tapeHeight * 0.53)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct StickySheetEdge: Shape {
    let lift: CGFloat
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        return Path { p in
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: w, y: 0))
            p.addLine(to: CGPoint(x: w, y: h - lift))
            p.addQuadCurve(to: CGPoint(x: w - lift, y: h),
                           control: CGPoint(x: w - lift * 0.12, y: h - lift * 0.10))
            p.addLine(to: CGPoint(x: 0, y: h))
            p.closeSubpath()
        }
    }
}

private struct StickyCornerCurl: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        return Path { p in
            p.move(to: CGPoint(x: 0, y: h))
            p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w * 0.72, y: h * 0.62))
            p.addQuadCurve(to: CGPoint(x: 0, y: h), control: CGPoint(x: w * 0.88, y: h * 0.90))
            p.closeSubpath()
        }
    }
}

private struct StickyTapeEdge: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, fray = min(1.5, h * 0.10)
        return Path { p in
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: w, y: 0))
            for i in 1...9 {
                p.addLine(to: CGPoint(x: i.isMultiple(of: 2) ? w : w - fray, y: h * CGFloat(i) / 9))
            }
            p.addLine(to: CGPoint(x: 0, y: h))
            for i in 1...9 {
                p.addLine(to: CGPoint(x: i.isMultiple(of: 2) ? 0 : fray, y: h * CGFloat(9 - i) / 9))
            }
            p.closeSubpath()
        }
    }
}

struct ClosedStickyThumbnail: UIViewRepresentable {
    let page: NotePage
    let stock: String
    let assets: URL
    let warm: Bool

    final class Thumbnail: UIView {
        let imageView = UIImageView()
        var page: NotePage?
        var assets: URL?
        var warm = true

        override init(frame: CGRect) {
            super.init(frame: frame)
            imageView.contentMode = .scaleAspectFit
            imageView.isUserInteractionEnabled = false
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.frame = bounds
            addSubview(imageView)
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("Programmatic thumbnail") }
    }

    func makeUIView(context: Context) -> Thumbnail {
        Thumbnail(frame: .zero)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Thumbnail, context: Context) -> CGSize? {
        // The shelf supplies the card frame. Letting UIImageView choose it from the
        // larger bitmap would center-crop handwriting outside the card's middle.
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: Thumbnail, context: Context) {
        var page = self.page
        if page.stickyColor == nil { page.stickyColor = stock }
        guard view.page != page || view.assets != assets || view.warm != warm else { return }
        let size = page.canvas.size
        let scale = min(300 / max(size.width, size.height), 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let thumbnail = CGSize(width: size.width * scale, height: size.height * scale)
        view.imageView.image = UIGraphicsImageRenderer(size: thumbnail, format: format).image { renderer in
            renderer.cgContext.scaleBy(x: scale, y: scale)
            PageRenderer.draw(page: page, assets: assets, in: renderer.cgContext, warm: warm)
        }
        view.page = page
        view.assets = assets
        view.warm = warm
    }
}
