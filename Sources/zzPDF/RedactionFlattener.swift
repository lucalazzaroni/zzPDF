import AppKit
import PDFKit

/// Makes redactions real. Burning a black rectangle into a page only covers the words:
/// the text objects underneath stay in the content stream, so the exported file can still
/// be searched, selected, and copied. The only way to remove them with PDFKit alone is to
/// replace the affected pages with a rendered image of themselves.
enum RedactionFlattener {
    /// Written into a redaction box's text, which is how a redaction is recognised. Other
    /// readers show this text when the box is clicked, so it says what the box is.
    static let marker = "Redaction — not yet applied"
    /// What earlier versions wrote, so their redactions are still recognised.
    private static let earlierMarkers: Set<String> = ["Redaction — export a flattened copy"]

    /// Rendering resolution for redacted pages. High enough for small print to stay
    /// readable, low enough that a page does not balloon the exported file.
    static let renderDPI: CGFloat = 200
    private static let maximumPixels = 40_000_000

    static func isRedaction(_ annotation: PDFAnnotation) -> Bool {
        guard let contents = annotation.contents else { return false }
        return contents == marker || earlierMarkers.contains(contents)
    }

    static func redactedPageIndexes(in document: PDFDocument) -> [Int] {
        (0..<document.pageCount).filter { index in
            document.page(at: index)?.annotations.contains(where: isRedaction) == true
        }
    }

    /// What exporting a final copy does, in words for someone who has never heard the word
    /// "flatten".
    static func exportWarning(redactedPageCount: Int) -> String {
        let base = """
        Everything you added — signatures, highlights, shapes, notes and filled-in form \
        fields — becomes part of the page. The copy looks the same in every app, and no one \
        can move, change or remove what you added. This document stays as it is.
        """
        guard redactedPageCount > 0 else { return base }
        let pages = redactedPageCount == 1 ? "1 page has" : "\(redactedPageCount) pages have"
        return """
        \(base)

        \(pages) redactions, so in the copy those pages become images and what is under the \
        black boxes is really gone. Their text can no longer be selected or searched.
        """
    }

    /// The page with its redactions burned in and the content under them gone for good.
    ///
    /// Its other annotations are left out of the image, so they can stay notes and
    /// highlights the reader can still change, and are moved across by the caller. On a
    /// rotated page they cannot be lined up with the upright image, so there they are
    /// burned in with everything else.
    static func applyingRedactions(to page: PDFPage) -> (page: PDFPage, keepsOtherAnnotations: Bool)? {
        let upright = page.rotation % 360 == 0
        let others = upright ? page.annotations.filter { !isRedaction($0) } : []
        let visibility = others.map { ($0, $0.shouldDisplay) }
        for (annotation, _) in visibility { annotation.shouldDisplay = false }
        defer { for (annotation, wasVisible) in visibility { annotation.shouldDisplay = wasVisible } }
        guard let rendered = rasterized(page) else { return nil }
        return (rendered, upright)
    }

    /// A copy of `document` in which every redacted page has become an image of itself.
    /// Returns `nil` when there is nothing to redact OR any page cannot be rendered.
    /// Callers must check for redactions first and fail closed on a rendering error.
    static func rasterizingRedactedPages(of document: PDFDocument) -> PDFDocument? {
        let redacted = redactedPageIndexes(in: document)
        guard !redacted.isEmpty else { return nil }
        guard let data = document.dataRepresentation(),
              let copy = PDFDocument(data: data),
              copy.pageCount == document.pageCount else { return nil }

        for index in redacted {
            guard let page = copy.page(at: index), let rendered = rasterized(page) else { return nil }
            copy.removePage(at: index)
            copy.insert(rendered, at: index)
        }
        return copy
    }

    private static func rasterized(_ page: PDFPage) -> PDFPage? {
        let box = PDFDisplayBox.cropBox
        let bounds = page.bounds(for: box)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        // A rotated page renders with its sides swapped, so the image, and the page built
        // from it, has to use the rotated extent.
        let rotated = abs(page.rotation % 180) == 90
        let pointSize = rotated
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size

        var scale = renderDPI / 72
        while Int(pointSize.width * scale) * Int(pointSize.height * scale) > maximumPixels, scale > 1 {
            scale -= 0.25
        }
        let pixelWidth = max(1, Int((pointSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((pointSize.height * scale).rounded()))

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.scaleBy(x: scale, y: scale)
        context.interpolationQuality = .high
        page.draw(with: box, to: context)

        guard let image = context.makeImage() else { return nil }
        let rendition = NSImage(cgImage: image, size: pointSize)
        guard let rasterizedPage = PDFPage(image: rendition) else { return nil }
        rasterizedPage.setBounds(CGRect(origin: .zero, size: pointSize), for: .mediaBox)
        return rasterizedPage
    }
}
