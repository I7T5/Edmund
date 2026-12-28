import Testing
import AppKit
@testable import EdmundCore

/// Markdown lets a table be written without its outer pipes and without the
/// spaces either side of the inner ones. It renders the same either way, so a
/// table arriving from somewhere else can look nothing like the ones this
/// editor writes — and the spaces, once there, are not content and should not
/// be deletable as if they were.

@Suite("Table normalization")
@MainActor
struct TableNormalizationTests {

    private func loadEditor(_ text: String) -> EditorTextView {
        let editor = makeEditor()
        editor.updateContentInset()
        editor.loadContent(text)
        ensureFullLayout(editor)
        layOutViewport(editor)
        return editor
    }

    // MARK: - The skeleton

    @Test("A row without outer pipes gains them")
    func rowGainsOuterPipes() {
        #expect(normalizedTableRow("a | b") == "| a | b |")
        #expect(normalizedTableRow(" no outer | border ") == "| no outer | border |")
        #expect(normalizedTableRow("---- | ----") == "| ---- | ---- |")
    }

    @Test("Pipes gain exactly one space either side")
    func pipesGainTheirSpaces() {
        #expect(normalizedTableRow("|a|b|") == "| a | b |")
        #expect(normalizedTableRow("|   a   |  b |") == "| a | b |")
    }

    /// The column count is the one thing that must never move: an empty cell is
    /// a cell. `splitTableRow` drops a whitespace-only first or last part to
    /// cope with outer pipes, which is why this does its own splitting.
    @Test("An empty cell survives, wherever it is")
    func emptyCellsSurvive() {
        #expect(normalizedTableRow("| | b | |") == "|  | b |  |")
        #expect(normalizedTableRow("a || b") == "| a |  | b |")
    }

    /// A `\|` is content (GFM Example 200), not a delimiter — on the way in and
    /// on the way out.
    @Test("An escaped pipe stays content")
    func escapedPipeIsContent() {
        #expect(normalizedTableRow("a \\| b | c") == "| a \\| b | c |")
    }

    @Test("Cell content is never reflowed")
    func contentIsUntouched() {
        let row = "| *emph* and `code`  with   inner spaces | b |"
        #expect(normalizedTableRow(row) == "| *emph* and `code`  with   inner spaces | b |")
    }

    @Test("A conventional table reports no change")
    func conventionalTableIsLeftAlone() {
        #expect(normalizedTableBlock("| a | b |\n| --- | --- |\n| c | d |") == nil)
        #expect(normalizedTableBlock("a | b\n--- | ---") == "| a | b |\n| --- | --- |")
    }

    /// Not a table: a line with no pipe at all is not a row, and the block
    /// normaliser must hand it back untouched rather than wrap it in pipes.
    @Test("A pipeless line is not a row")
    func pipelessLineIsUntouched() {
        #expect(normalizedTableRow("just prose") == "just prose")
    }

    // MARK: - Creating

    /// A table this editor makes is already conventional, and stays that way:
    /// the normaliser reporting "no change" is the check, so the two cannot
    /// drift apart if either is edited later.
    @Test("A newly created table needs no tidying")
    func createdTableIsAlreadyConventional() {
        let editor = loadEditor("Intro.\n")
        editor.setSelectedRange(NSRange(location: (editor.rawSource as NSString).length,
                                        length: 0))
        editor.formatTable(nil)
        guard let table = editor.blocks.first(where: { $0.kind == .table }) else {
            Issue.record("no table was created")
            return
        }
        let source = (editor.rawSource as NSString).substring(with: table.range)
        #expect(source.contains("|"))
        #expect(normalizedTableBlock(source) == nil,
                "a freshly created table came out needing normalization: \(source)")
    }

    // MARK: - Pasting

    @Test("Pasting an incomplete table fills its pipes")
    func pasteNormalizesTheTable() {
        let editor = loadEditor("Intro.\n\nno outer | border\n---- | ----\nc21 | c22\n")
        let ns = editor.rawSource as NSString
        editor.normalizeTableDelimiters(in: ns.range(of: "no outer"))
        #expect(editor.rawSource.contains("| no outer | border |"))
        #expect(editor.rawSource.contains("| ---- | ---- |"))
        #expect(editor.rawSource.contains("| c21 | c22 |"))
        // The prose either side is not a table and is not touched.
        #expect(editor.rawSource.hasPrefix("Intro.\n\n"))
    }

    @Test("A span touching no table changes nothing")
    func normalizingSparesEverythingElse() {
        let editor = loadEditor("Intro | not a table.\n\n| a | b |\n| --- | --- |\n| c | d |\n")
        let before = editor.rawSource
        editor.normalizeTableDelimiters(in: NSRange(location: 0, length: 6))
        #expect(editor.rawSource == before)
    }

    // MARK: - The padding is not content

    @Test("Backspace stops at a cell's text")
    func backspaceKeepsThePadding() {
        let editor = loadEditor("Intro.\n\n| a | b |\n| --- | --- |\n| c21 | d |\n")
        let ns = editor.rawSource as NSString
        let text = ns.range(of: "c21")
        let before = editor.rawSource

        // At the cell's first character: the space behind it is the pad.
        editor.setSelectedRange(NSRange(location: text.location, length: 0))
        #expect(editor.tableCellPadding(at: text.location - 1))
        editor.deleteBackward(nil)
        #expect(editor.rawSource == before)

        // One in from there is ordinary text and deletes as usual.
        editor.setSelectedRange(NSRange(location: text.location + 1, length: 0))
        editor.deleteBackward(nil)
        #expect(editor.rawSource != before)
        #expect(editor.rawSource.contains("| 21 | d |"))
    }

    @Test("Forward delete stops at a cell's text")
    func forwardDeleteKeepsThePadding() {
        let editor = loadEditor("Intro.\n\n| a | b |\n| --- | --- |\n| c21 | d |\n")
        let ns = editor.rawSource as NSString
        let text = ns.range(of: "c21")
        let before = editor.rawSource

        editor.setSelectedRange(NSRange(location: text.upperBound, length: 0))
        #expect(editor.tableCellPadding(at: text.upperBound))
        editor.deleteForward(nil)
        #expect(editor.rawSource == before)
    }

    /// Backspace and forward-delete were the obvious paths; ⌥⌫ (delete word)
    /// and ⌘⌫ (delete to line start) were not, and a table row is one line, so
    /// ⌘⌫ would have taken every pipe before the caret. All of them route
    /// through `shouldChangeText`, which is where the structure is guarded now.
    @Test("Word and line deletes cannot take a pipe")
    func wordAndLineDeletesSpareTheStructure() {
        for action in [#selector(NSTextView.deleteWordBackward(_:)),
                       #selector(NSTextView.deleteWordForward(_:)),
                       #selector(NSTextView.deleteToBeginningOfLine(_:)),
                       #selector(NSTextView.deleteToEndOfLine(_:))] {
            let editor = loadEditor("Intro.\n\n| aa | bb |\n| --- | --- |\n| c21 | d22 |\n")
            let ns = editor.rawSource as NSString
            let before = editor.rawSource
            // Caret in the middle of a body cell, where a word/line delete would
            // otherwise run past the cell into the delimiters.
            let mid = ns.range(of: "c21").location + 1
            editor.setSelectedRange(NSRange(location: mid, length: 0))
            editor.perform(action, with: nil)
            #expect(editor.rawSource.components(separatedBy: "|").count
                    == before.components(separatedBy: "|").count,
                    "\(action) changed the pipe count")
        }
    }

    /// A selection spanning a pipe is a block of two cells. Deleting it clears
    /// their contents — the pipe between them stays, so the cells never merge.
    /// Typing over it is refused outright: a replacement string cannot land
    /// across the structure the way a clear can.
    @Test("An edit spanning a pipe never merges the cells")
    func editAcrossAPipeNeverMerges() {
        let editor = loadEditor("Intro.\n\n| aa | bb |\n| --- | --- |\n| c21 | d22 |\n")
        let ns = editor.rawSource as NSString
        let from = ns.range(of: "c21").location + 1     // inside c21
        let to = ns.range(of: "d22").location + 1       // inside d22, across the pipe
        let pipes = editor.rawSource.filter { $0 == "|" }.count

        // Delete clears the two cells; the row's pipe count is unchanged.
        editor.setSelectedRange(NSRange(location: from, length: to - from))
        editor.deleteBackward(nil)
        #expect(editor.rawSource.filter { $0 == "|" }.count == pipes,
                "a cross-pipe delete took a pipe")
        #expect(editor.rawSource.contains("|  |  |"), "the cells were not cleared")

        // Type-over is refused: the structure guard turns it away whole.
        let restored = "Intro.\n\n| aa | bb |\n| --- | --- |\n| c21 | d22 |\n"
        editor.loadContent(restored)
        let ns2 = editor.rawSource as NSString
        let f2 = ns2.range(of: "c21").location + 1
        let t2 = ns2.range(of: "d22").location + 1
        editor.setSelectedRange(NSRange(location: f2, length: t2 - f2))
        editor.insertText("x", replacementRange: editor.selectedRange())
        #expect(editor.rawSource == restored, "a cross-pipe type-over went through")
    }

    /// Backspacing at the start of the first column would delete the newline
    /// joining the row to the one above and merge them — the first column's
    /// version of the cross-pipe merge every other column is already guarded
    /// against. The row-joining newline is structural too.
    @Test("Backspace at the first column's start cannot merge rows")
    func firstColumnStartCannotMerge() {
        let editor = loadEditor("Intro.\n\n| a | b |\n| --- | --- |\n| c1 | d1 |\n| c2 | d2 |\n")
        let ns = editor.rawSource as NSString
        let before = editor.rawSource
        // Caret at the very start of the second body row (before its opening pipe).
        let lineStart = ns.range(of: "| c2").location
        editor.setSelectedRange(NSRange(location: lineStart, length: 0))
        editor.deleteBackward(nil)
        #expect(editor.rawSource == before, "the row merged into the one above")
        // Forward-delete at a row's end would make the same merge from below.
        let rowEnd = ns.range(of: "| c1 | d1 |").upperBound
        editor.setSelectedRange(NSRange(location: rowEnd, length: 0))
        editor.deleteForward(nil)
        #expect(editor.rawSource == before, "a forward-delete merged the next row up")
    }

    /// A selection holding the whole table takes no delimiter out from under
    /// it: the table goes too (issue #438).
    @Test("A selection holding whole tables deletes them", arguments: [
        "Intro.\n\n| a | b |\n| --- | --- |\n| c | d |",
        "Intro.\n\n| a | b |\n| --- | --- |\n| c | d |\n",
        "| a | b |\n| --- | --- |\n| c | d |\n\nOutro.\n",
        "Intro.\n\n| a |\n| --- |\n| c |\n\nMid.\n\n| b |\n| --- |\n| d |\n\nOutro.\n",
    ])
    func selectAllDeletesTables(doc: String) {
        let deletes: [(EditorTextView) -> Void] = [
            { $0.deleteBackward(nil) }, { $0.deleteForward(nil) },
            { $0.insertText("", replacementRange: $0.selectedRange()) },
        ]
        for delete in deletes {
            let editor = loadEditor(doc)
            editor.selectAll(nil)
            delete(editor)
            #expect(editor.rawSource.isEmpty)
            #expect(editor.textStorage?.string.isEmpty == true)
            editor.undo(nil)
            #expect(editor.rawSource == doc)
        }
    }

    @Test("Typing over a selection holding a whole table replaces it")
    func typeOverWholeTable() {
        let editor = loadEditor("Intro.\n\n| a | b |\n| --- | --- |\n| c | d |\n\nOutro.\n")
        let ns = editor.rawSource as NSString
        let from = ns.range(of: "Intro.").location, to = ns.range(of: "Outro.").location
        editor.setSelectedRange(NSRange(location: from, length: to - from))
        editor.insertText("x", replacementRange: editor.selectedRange())
        #expect(editor.rawSource == "xOutro.\n")
    }

    /// ⌘A in a document opening with a table was trimmed to its first cell, so
    /// Delete and Copy took one cell. Also after a drag across cells, which
    /// leaves its own whole-cell rule switched on.
    @Test("Select All takes a document that opens with a table whole", arguments: [false, true])
    func selectAllFromLeadingTable(afterCellDrag: Bool) {
        let doc = "| a | b |\n| --- | --- |\n| c | d |\n\nOutro.\n"
        let editor = loadEditor(doc)
        editor.tableDragCrossedCells = afterCellDrag
        editor.selectAll(nil)
        #expect(editor.selectedRange() == NSRange(location: 0, length: (doc as NSString).length))
    }

    /// One table held whole does not open up the next one.
    @Test("A selection ending inside a table is still refused", arguments: [
        "| b |", "| c |", "| d |",
    ])
    func partialTableStaysRefused(to: String) {
        let doc = "Intro.\n\n| a |\n| --- |\n| c |\n\nMid.\n\n| b |\n| --- |\n| d |\n\nOutro.\n"
        let editor = loadEditor(doc)
        let ns = editor.rawSource as NSString
        let end = ns.range(of: to).location + 2
        editor.setSelectedRange(NSRange(location: 0, length: end))
        editor.deleteBackward(nil)
        #expect(editor.rawSource == doc)
    }

    /// A newline outside a table still deletes — the guard is table-only.
    @Test("A newline in prose still deletes")
    func proseNewlineStillDeletes() {
        let editor = loadEditor("one\ntwo\n")
        let ns = editor.rawSource as NSString
        editor.setSelectedRange(NSRange(location: ns.range(of: "two").location, length: 0))
        editor.deleteBackward(nil)
        #expect(editor.rawSource.hasPrefix("onetwo"))
    }

    /// The escaped pipe in a cell is content, and deletes like any character.
    @Test("An escaped pipe in a cell still deletes")
    func escapedPipeDeletes() {
        let editor = loadEditor("Intro.\n\n| a | b |\n| --- | --- |\n| x\\|y | d |\n")
        let ns = editor.rawSource as NSString
        let esc = ns.range(of: "\\|")   // the two-character escaped pipe
        // Backspace with the caret just after the escaped pipe removes only the
        // pipe — it is content, not a delimiter — leaving the backslash behind.
        editor.setSelectedRange(NSRange(location: esc.upperBound, length: 0))
        editor.deleteBackward(nil)
        #expect(editor.rawSource.contains("| x\\y | d |"))
    }

    /// Outside a table the same characters are ordinary text.
    @Test("A space beside a pipe in prose is not padding")
    func proseIsNotPadding() {
        let editor = loadEditor("a | b\n")
        let ns = editor.rawSource as NSString
        #expect(!editor.tableCellPadding(at: ns.range(of: "|").location - 1))
    }
}
