import AppKit
import PDFKit

@main
@MainActor
struct RedactionSmoke {
    static let secret = "SEGRETO 12345"
    static let keep = "Questa riga resta leggibile"

    static func main() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zzpdf-redaction-smoke-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = makeSourcePDF(in: directory)
        guard let document = PDFDocument(url: source),
              let first = document.page(at: 0),
              let second = document.page(at: 1) else {
            fail("The prepared document could not be opened")
        }

        let redaction = PDFAnnotation(
            bounds: CGRect(x: 25, y: 115, width: 180, height: 24),
            forType: .square,
            withProperties: nil
        )
        redaction.color = .black
        redaction.interiorColor = .black
        redaction.contents = RedactionFlattener.marker
        let border = PDFBorder()
        border.lineWidth = 0
        redaction.border = border
        first.addAnnotation(redaction)

        check(
            RedactionFlattener.redactedPageIndexes(in: document) == [0],
            "The redacted page was not recognized"
        )
        check(
            RedactionFlattener.exportWarning(redactedPageCount: 1).contains("1 page"),
            "The export warning does not mention the redacted page"
        )
        check(
            !RedactionFlattener.exportWarning(redactedPageCount: 1).lowercased().contains("flatten"),
            "The export warning still talks about flattening, which no reader understands"
        )
        check(
            !RedactionFlattener.exportWarning(redactedPageCount: 0).contains("image"),
            "The export warning mentions rasterizing even without a redaction"
        )

        // Burning the annotation in is not enough on its own: the words stay in the file.
        let burnedIn = directory.appendingPathComponent("burned-in.pdf")
        check(
            document.write(to: burnedIn, withOptions: [.burnInAnnotationsOption: true]),
            "The burn-in comparison file could not be written"
        )
        if let reopened = PDFDocument(url: burnedIn) {
            check(
                !reopened.findString(secret, withOptions: .caseInsensitive).isEmpty,
                "This test no longer proves anything: PDFKit now drops burned-over text by itself"
            )
        }

        // The export the app actually performs has to remove them.
        guard let flattened = RedactionFlattener.rasterizingRedactedPages(of: document) else {
            fail("Flattening a redacted document returned nothing to export")
        }
        let exported = directory.appendingPathComponent("flattened.pdf")
        check(
            flattened.write(to: exported, withOptions: [.burnInAnnotationsOption: true]),
            "The flattened copy could not be written"
        )
        guard let result = PDFDocument(url: exported) else { fail("The flattened copy could not be reopened") }
        check(result.pageCount == 2, "The flattened copy has \(result.pageCount) pages instead of 2")
        check(
            result.findString(secret, withOptions: .caseInsensitive).isEmpty,
            "The redacted text is still searchable in the exported copy"
        )
        check(
            (result.page(at: 0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "The redacted page still exposes extractable text"
        )
        check(
            result.page(at: 0)?.annotations.isEmpty == true,
            "The rasterized page still carries annotations"
        )

        // Untouched pages keep their text: only redacted pages become images.
        check(
            !result.findString(keep, withOptions: .caseInsensitive).isEmpty,
            "A page without redactions lost its text"
        )

        // Page geometry survives rasterizing, including a rotated page.
        let originalBounds = first.bounds(for: .cropBox)
        let exportedBounds = result.page(at: 0)?.bounds(for: .cropBox) ?? .zero
        check(
            abs(exportedBounds.width - originalBounds.width) < 1
                && abs(exportedBounds.height - originalBounds.height) < 1,
            "The rasterized page measures \(exportedBounds.size) instead of \(originalBounds.size)"
        )

        second.rotation = 90
        let rotated = PDFAnnotation(
            bounds: CGRect(x: 25, y: 115, width: 180, height: 24),
            forType: .square,
            withProperties: nil
        )
        rotated.color = .black
        rotated.interiorColor = .black
        rotated.contents = RedactionFlattener.marker
        rotated.border = border
        second.addAnnotation(rotated)
        guard let bothFlattened = RedactionFlattener.rasterizingRedactedPages(of: document),
              let rotatedPage = bothFlattened.page(at: 1) else {
            fail("Flattening a rotated redacted page returned nothing")
        }
        let rotatedBounds = rotatedPage.bounds(for: .cropBox)
        let expected = second.bounds(for: .cropBox)
        check(
            abs(rotatedBounds.width - expected.height) < 1 && abs(rotatedBounds.height - expected.width) < 1,
            "A rotated page rasterized to \(rotatedBounds.size) instead of the rotated \(expected.size)"
        )

        // A document with no redaction is left alone so its text stays intact.
        guard let plain = PDFDocument(url: source) else { fail("The plain document could not be reopened") }
        check(
            RedactionFlattener.rasterizingRedactedPages(of: plain) == nil,
            "A document without redactions was rasterized anyway"
        )

        applyingInPlace(source: source, in: directory)
        print("Redaction flattening smoke test passed.")
    }

    /// Redactions applied in the document itself, without exporting anything.
    ///
    /// A redaction used to become real only in an exported "flattened" copy. In the
    /// document the box only covered the text, anyone could delete it, and saving kept
    /// the words underneath.
    @MainActor
    private static func applyingInPlace(source: URL, in directory: URL) {
        let suite = "it.lucalazzaroni.zzpdf.tests.redaction.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = PDFWorkspace(
            preferences: AppPreferences(defaults: defaults),
            recoveryStore: TemporaryRecoveryStore(directoryURL: directory.appendingPathComponent("R"))
        )
        workspace.load(source)
        guard let document = workspace.pdfDocument, let page = document.page(at: 0) else { fail("No page to redact") }
        check(!workspace.applyRedactions(confirm: false), "Applying with nothing marked claimed to do something")

        // A box drawn with the redaction tool, and a note of the reader's elsewhere on the page.
        workspace.activeTool = .redact
        workspace.addAnnotation(at: CGPoint(x: 25, y: 139), on: page,
                                dragPoints: [CGPoint(x: 25, y: 115), CGPoint(x: 205, y: 139)])
        let note = PDFAnnotation(bounds: CGRect(x: 240, y: 20, width: 24, height: 24), forType: .text, withProperties: nil)
        note.contents = "Da ricontrollare"
        page.addAnnotation(note)
        check(workspace.pendingRedactionCount == 1, "The redaction box was not counted as waiting")

        check(workspace.applyRedactions(confirm: false), "The redaction could not be applied")
        guard let applied = document.page(at: 0) else { fail("The redacted page is gone") }
        check(document.findString(secret, withOptions: .caseInsensitive).isEmpty, "The redacted words are still in the document")
        check(workspace.pendingRedactionCount == 0, "The box was still waiting after being applied")
        check(applied.annotations.contains { $0.contents == "Da ricontrollare" },
              "The reader's note on the page did not survive the redaction")
        check(document.pageCount == 2, "Applying a redaction changed the number of pages")

        // It goes back in one step, box and words both, and comes back in one.
        workspace.undo()
        check(!document.findString(secret, withOptions: .caseInsensitive).isEmpty, "Undo did not bring the words back")
        check(workspace.pendingRedactionCount == 1, "Undo did not bring the box back")
        check(document.page(at: 0)?.annotations.contains { $0.contents == "Da ricontrollare" } == true,
              "Undo lost the reader's note")
        workspace.redo()
        check(document.findString(secret, withOptions: .caseInsensitive).isEmpty, "Redo did not remove the words again")

        // Saved, the words stay gone.
        let saved = directory.appendingPathComponent("redatto.pdf")
        check(workspace.pdfDocument?.write(to: saved) == true, "The redacted document could not be saved")
        check(PDFDocument(url: saved)?.findString(secret, withOptions: .caseInsensitive).isEmpty == true,
              "The saved document still holds the redacted words")

        // A box made by an earlier version is still recognised as a redaction.
        let earlier = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 10, height: 10), forType: .square, withProperties: nil)
        earlier.contents = "Redaction — export a flattened copy"
        check(RedactionFlattener.isRedaction(earlier), "A redaction from an earlier version was not recognised")
    }

    private static func makeSourcePDF(in directory: URL) -> URL {
        let url = directory.appendingPathComponent("source.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            fail("The test PDF context could not be created")
        }
        for text in [secret, keep] {
            context.beginPDFPage(nil)
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let attributed = NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: NSColor.black]
            )
            context.textPosition = CGPoint(x: 30, y: 120)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    private static func check(_ condition: Bool, _ message: @autoclosure () -> String) {
        guard condition else { fail(message()) }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("Redaction flattening smoke test failed: \(message)\n".utf8))
        exit(1)
    }
}
