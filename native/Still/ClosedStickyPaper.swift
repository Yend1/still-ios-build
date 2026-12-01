import SwiftUI
import UIKit

/// The cover's paper and tape are display-only. The editor underneath still
/// receives the Pencil directly and the stationery never becomes notebook ink.
struct ClosedStickyPaper<Content: View>: View {
    let color: String
    let miniature: Bool
    var showsTape = true
    var restingShadow = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let corner = min(size.width, size.height) * (miniature ? 0.10 : 0.085)
            let sheet = StickySheetEdge(lift: corner)
            let paper = Color(hex: color)
            ZStack {
                sheet.fill(paper)
                    .shadow(color: Color.brown.opacity(restingShadow ? 0.21 : 0), radius: miniature ? 2 : 5, x: 1, y: miniature ? 3 : 6)
                    .shadow(color: .black.opacity(restingShadow ? 0.12 : 0), radius: 0.7, x: 0, y: 0.8)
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
                if showsTape { ClosedStickyTape(sheetWidth: size.width, miniature: miniature) }
            }
        }
    }
}

struct ClosedStickyTape: View {
    let sheetWidth: CGFloat
    let miniature: Bool

    var body: some View {
        let width = min(sheetWidth * (miniature ? 0.36 : 0.37), miniature ? 52 : 144)
        let height = width * 354 / 2140
        Image("StickyTape")
            .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            .frame(width: width, height: height)
            .opacity(0.74)
            .shadow(color: .black.opacity(0.10), radius: 0.45, x: 0.1, y: 0.65)
            .rotationEffect(.degrees(miniature ? -2.4 : -1.8))
            .offset(x: -width * 0.035, y: -height * 0.48)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
