import AppKit
import PDFKit

/// Several saved signatures, chosen from the signature tool.
///
/// There used to be one signature: drawing or importing another replaced it, so someone
/// who signs with a full signature in one place and initials in another redrew one of them
/// every time.
@main
@MainActor
struct SignatureLibrarySmoke {
    static func main() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zzpdf-signatures-smoke-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // The single signature an earlier version kept is not lost: it becomes the first in
        // the list, and the old keys make way for the list.
        let legacySuite = "it.lucalazzaroni.zzpdf.tests.signatures.legacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        let legacy = AppPreferences(defaults: legacyDefaults)
        legacy.signatureStrokes = [[CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)]]
        let migrated = PDFWorkspace(
            preferences: AppPreferences(defaults: legacyDefaults),
            recoveryStore: TemporaryRecoveryStore(directoryURL: directory.appendingPathComponent("R1"))
        )
        check(migrated.signatures.count == 1, "The old signature became \(migrated.signatures.count) signatures")
        check(migrated.hasSignature, "The old signature is not ready to place")
        check(migrated.savedSignature.first?.count == 2, "The old signature lost its strokes")
        migrated.signatures = migrated.signatures
        check(legacyDefaults.array(forKey: "signatureStrokes") == nil, "The old signature was kept twice")

        // A fresh start has none, and two can be kept side by side.
        let suite = "it.lucalazzaroni.zzpdf.tests.signatures.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        let workspace = PDFWorkspace(
            preferences: preferences,
            recoveryStore: TemporaryRecoveryStore(directoryURL: directory.appendingPathComponent("R2"))
        )
        check(workspace.signatures.isEmpty && !workspace.hasSignature, "A fresh start already had a signature")

        let full = [[CGPoint(x: 0.05, y: 0.6), CGPoint(x: 0.5, y: 0.3), CGPoint(x: 0.95, y: 0.6)]]
        workspace.useDrawnSignature(full)
        guard let fullID = workspace.activeSignatureID else { fail("Drawing a signature did not make it the active one") }
        check(workspace.activeTool == .signature, "Saving a signature did not pick the tool up")

        let red = NSImage(size: NSSize(width: 120, height: 40))
        red.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 120, height: 40).fill(); red.unlockFocus()
        workspace.addSignature(SavedSignature(imageData: red.pngData))
        check(workspace.signatures.count == 2, "A second signature replaced the first instead of joining it")
        check(workspace.signatureImage != nil, "The image signature is not the active one")

        // They are remembered, along with which one is in use.
        let reloaded = PDFWorkspace(
            preferences: AppPreferences(defaults: defaults),
            recoveryStore: TemporaryRecoveryStore(directoryURL: directory.appendingPathComponent("R3"))
        )
        check(reloaded.signatures.count == 2, "The saved signatures did not survive a restart")
        check(reloaded.activeSignatureID == workspace.activeSignatureID, "The signature in use was forgotten")

        // Choosing one is what the tool then places.
        workspace.chooseSignature(fullID)
        workspace.load(makePDF(in: directory))
        guard let docPage = workspace.pdfDocument?.page(at: 0) else { fail("The fixture has no page") }
        workspace.activeTool = .signature
        workspace.addAnnotation(at: CGPoint(x: 60, y: 300), on: docPage)
        check(docPage.annotations.contains { $0.isSubtype(.ink) }, "Choosing the drawn signature did not place a drawing")
        check(!docPage.annotations.contains { $0 is ImageStampAnnotation }, "The image signature was placed instead")

        // Forgetting one leaves the others, and moves the tool on to one that is left.
        workspace.deleteSignature(fullID)
        check(workspace.signatures.count == 1, "Forgetting one signature forgot \(2 - workspace.signatures.count)")
        check(workspace.activeSignatureID == workspace.signatures.first?.id, "The tool was left on a forgotten signature")
        check(docPage.annotations.contains { $0.isSubtype(.ink) }, "Forgetting a signature took it off the page it was placed on")

        print("Signature library smoke test passed.")
    }

    private static func makePDF(in directory: URL) -> URL {
        let url = directory.appendingPathComponent("da-firmare.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 400)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else { fail("No PDF context") }
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        return url
    }

    private static func check(_ condition: Bool, _ message: @autoclosure () -> String) {
        guard condition else { fail(message()) }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("Signature library smoke test failed: \(message)\n".utf8))
        exit(1)
    }
}
