import Foundation
import ProjectArchive
import Testing

@testable import DocumentImport

private let w =
    #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture""#

private let styles = """
    <w:styles \(w)>
      <w:style w:type="paragraph" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
      <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/></w:style>
      <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
      <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Heading1"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
      <w:style w:type="paragraph" w:styleId="Ueberschrift3"><w:name w:val="heading 3"/></w:style>
      <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/></w:style>
      <w:style w:type="paragraph" w:styleId="Code"><w:name w:val="Source Code"/><w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr></w:style>
      <w:style w:type="paragraph" w:styleId="ListBullet"><w:name w:val="List Bullet"/><w:pPr><w:numPr><w:numId w:val="1"/></w:numPr></w:pPr></w:style>
      <w:style w:type="character" w:styleId="Strong"><w:name w:val="Strong"/></w:style>
    </w:styles>
    """

private let numbering = """
    <w:numbering \(w)>
      <w:abstractNum w:abstractNumId="10"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl><w:lvl w:ilvl="1"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
      <w:abstractNum w:abstractNumId="20"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
      <w:num w:numId="1"><w:abstractNumId w:val="10"/></w:num>
      <w:num w:numId="2"><w:abstractNumId w:val="20"/></w:num>
    </w:numbering>
    """

/// A Word document with `body` as the content of `w:body`.
private func docx(
    _ body: String, footnotes: String? = nil, endnotes: String? = nil, comments: String? = nil,
    relationships: String = "", media: [String: Data] = [:], core: String? = nil, numbering: String = numbering
) throws -> Data {
    var files: [String: String] = [
        "[Content_Types].xml": #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>"#,
        "_rels/.rels": """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """,
        "word/document.xml": "<w:document \(w)><w:body>\(body)<w:sectPr/></w:body></w:document>",
        "word/styles.xml": styles,
        "word/numbering.xml": numbering,
        "word/_rels/document.xml.rels":
            #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
            + relationships + "</Relationships>",
    ]
    if let footnotes { files["word/footnotes.xml"] = "<w:footnotes \(w)>\(footnotes)</w:footnotes>" }
    if let endnotes { files["word/endnotes.xml"] = "<w:endnotes \(w)>\(endnotes)</w:endnotes>" }
    if let comments { files["word/comments.xml"] = "<w:comments \(w)>\(comments)</w:comments>" }
    if let core { files["docProps/core.xml"] = core }
    var entries = files.sorted { $0.key < $1.key }.map { ZipArchive.Entry.file($0.key, Data($0.value.utf8)) }
    entries += media.sorted { $0.key < $1.key }.map { ZipArchive.Entry.file($0.key, $0.value) }
    return try ZipArchive.write(entries)
}

private func p(_ runs: String, style: String? = nil, properties: String = "") -> String {
    let styleXML = style.map { #"<w:pStyle w:val="\#($0)"/>"# } ?? ""
    return "<w:p><w:pPr>\(styleXML)\(properties)</w:pPr>\(runs)</w:p>"
}

private func r(_ text: String, _ properties: String = "") -> String {
    #"<w:r><w:rPr>\#(properties)</w:rPr><w:t xml:space="preserve">\#(text)</w:t></w:r>"#
}

private func t(_ value: String, _ style: ImportedTextStyle = []) -> ImportedInline { .text(value, style) }

@Suite("Word import")
struct DocxReaderTests {
    @Test func readsHeadingsTitleAndFormatting() throws {
        let body = [
            p(r("Jahresbericht"), style: "Title"),
            p(r("Einleitung"), style: "Heading1"),
            p(r("Details"), style: "Heading2"),
            p(r("Tiefer"), style: "Ueberschrift3"),
            p(r("Gliederung"), properties: #"<w:outlineLvl w:val="3"/>"#),
            p(
                r("Normal ") + r("fett", "<w:b/>") + r(" ") + r("kursiv", "<w:i/>") + r(" ")
                    + r("unter", #"<w:u w:val="single"/>"#) + r(" ") + r("weg", "<w:strike/>") + r(" H")
                    + r("2", #"<w:vertAlign w:val="subscript"/>"#) + r("O x")
                    + r("2", #"<w:vertAlign w:val="superscript"/>"#)
                    + r(" ") + r("nicht fett", #"<w:b w:val="0"/>"#) + r(" ")
                    + r("stark", #"<w:rStyle w:val="Strong"/>"#)
                    + #"<w:r><w:rPr><w:rFonts w:ascii="Courier New"/></w:rPr><w:t>code</w:t></w:r>"#),
            p(r("Mitte"), properties: #"<w:jc w:val="center"/>"#),
            p(#"<w:r><w:t>A</w:t><w:tab/><w:t>B</w:t><w:br/><w:t>C</w:t></w:r>"#),
            p(""),
        ].joined()
        let document = try DocxReader.read(docx(body))
        #expect(document.title == "Jahresbericht")
        #expect(
            document.blocks == [
                .title([t("Jahresbericht")]),
                .heading(level: 1, [t("Einleitung")]),
                .heading(level: 2, [t("Details")]),
                .heading(level: 3, [t("Tiefer")]),
                .heading(level: 4, [t("Gliederung")]),
                .paragraph([
                    t("Normal "), t("fett", .bold), t(" "), t("kursiv", .italic), t(" "),
                    t("unter", .underline), t(" "), t("weg", .strikethrough), t(" H"),
                    t("2", .subscript), t("O x"), t("2", .superscript), t(" nicht fett "),
                    t("stark", .bold), t("code", .monospace),
                ]),
                .paragraph([t("Mitte")], alignment: .center),
                .paragraph([t("A B"), .lineBreak, t("C")]),
            ])
    }

    @Test func nestsListsByLevel() throws {
        let item = { (text: String, numID: Int, level: Int) in
            p(r(text), properties: #"<w:numPr><w:ilvl w:val="\#(level)"/><w:numId w:val="\#(numID)"/></w:numPr>"#)
        }
        let body = [
            item("Eins", 1, 0), item("Unterpunkt a", 1, 1), item("Unterpunkt b", 1, 1), item("Zwei", 1, 0),
            p(r("Dazwischen")),
            item("Erstens", 2, 0), item("Zweitens", 2, 0),
            p(r("Per Stil"), style: "ListBullet"),
        ].joined()
        let document = try DocxReader.read(docx(body))
        #expect(
            document.blocks == [
                .list(
                    ordered: false,
                    items: [
                        [
                            .paragraph([t("Eins")]),
                            .list(
                                ordered: true,
                                items: [[.paragraph([t("Unterpunkt a")])], [.paragraph([t("Unterpunkt b")])]]),
                        ],
                        [.paragraph([t("Zwei")])],
                    ]),
                .paragraph([t("Dazwischen")]),
                .list(ordered: true, items: [[.paragraph([t("Erstens")])], [.paragraph([t("Zweitens")])]]),
                .list(ordered: false, items: [[.paragraph([t("Per Stil")])]]),
            ])
    }

    @Test func readsTablesWithMergedCells() throws {
        let cell = { (text: String, properties: String) in "<w:tc><w:tcPr>\(properties)</w:tcPr>\(p(r(text)))</w:tc>" }
        let body = """
            <w:tbl><w:tblGrid><w:gridCol/><w:gridCol/><w:gridCol/></w:tblGrid>
            <w:tr><w:trPr><w:tblHeader/></w:trPr>\(cell("Name", ""))\(cell("Wert", #"<w:gridSpan w:val="2"/>"#))</w:tr>
            <w:tr>\(cell("A", #"<w:vMerge w:val="restart"/>"#))\(cell("1", ""))\(cell("2", ""))</w:tr>
            <w:tr>\(cell("", "<w:vMerge/>"))\(cell("3", ""))\(cell("4", ""))</w:tr>
            </w:tbl>
            """
        let document = try DocxReader.read(docx(body))
        guard case .table(let table) = try #require(document.blocks.first) else {
            Issue.record("no table")
            return
        }
        #expect(table.columnCount == 3)
        #expect(table.headerRows == 1)
        #expect(table.rows.map(\.count) == [2, 3, 2])
        #expect(table.rows[0][1].columnSpan == 2)
        #expect(table.rows[1][0].rowSpan == 2)
        #expect(table.rows[2][0].blocks == [.paragraph([t("3")])])
    }

    @Test func readsLinksPicturesAndBookmarks() throws {
        let relationships = """
            <Relationship Id="rLink" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://typst.app" TargetMode="External"/>
            <Relationship Id="rImg" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>
            """
        let drawing = """
            <w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="1" name="Bild 1" descr="Ein Logo"/>
            <a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rImg"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>
            </wp:inline></w:drawing></w:r>
            """
        let body = [
            p(#"<w:bookmarkStart w:id="0" w:name="ziel"/>"# + r("Ziel") + #"<w:bookmarkEnd w:id="0"/>"#),
            p(
                #"<w:hyperlink r:id="rLink">\#(r("Typst"))</w:hyperlink> und <w:hyperlink w:anchor="ziel">\#(r("zurück"))</w:hyperlink>"#
            ),
            p(drawing),
        ].joined()
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let document = try DocxReader.read(
            docx(body, relationships: relationships, media: ["word/media/image1.png": png]))
        #expect(document.blocks[0] == .paragraph([.bookmark("ziel"), t("Ziel")]))
        #expect(
            document.blocks[1]
                == .paragraph([
                    .link(.url("https://typst.app"), [t("Typst")]), .link(.bookmark("ziel"), [t("zurück")]),
                ]))
        #expect(
            document.blocks[2]
                == .paragraph([
                    .image(ImportedImage(mediaID: "word/media/image1.png", alt: "Ein Logo", width: 100, height: 50))
                ]))
        #expect(document.media["word/media/image1.png"] == ImportedMedia(fileName: "image1.png", data: png))
    }

    @Test func readsFootnotesEndnotesAndCountsWhatIsLeftOut() throws {
        let footnotes = """
            <w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
            <w:footnote w:id="1"><w:p><w:r><w:footnoteRef/></w:r>\(r(" Eine Fußnote."))</w:p></w:footnote>
            """
        let endnotes = #"<w:endnote w:id="2"><w:p>\#(r("Endnote"))</w:p></w:endnote>"#
        let comments = #"<w:comment w:id="0"><w:p>\#(r("Kommentar"))</w:p></w:comment>"#
        let body = p(
            r("Text") + #"<w:r><w:footnoteReference w:id="1"/></w:r>"# + #"<w:r><w:endnoteReference w:id="2"/></w:r>"#
                + #"<w:ins w:id="5">\#(r(" neu"))</w:ins><w:del w:id="6"><w:r><w:delText>alt</w:delText></w:r></w:del>"#
        )
        let document = try DocxReader.read(docx(body, footnotes: footnotes, endnotes: endnotes, comments: comments))
        #expect(
            document.blocks == [
                .paragraph([
                    t("Text"), .footnote([.paragraph([t("Eine Fußnote.")])]),
                    .footnote([.paragraph([t("Endnote")])]), t(" neu"),
                ])
            ])
        let features = Set(document.notes.map(\.feature))
        #expect(features == ["Comments", "Tracked changes", "Endnotes"])
        let dispositions = Dictionary(uniqueKeysWithValues: document.notes.map { ($0.feature, $0.disposition) })
        #expect(
            dispositions == ["Comments": .keptAsMetadata, "Tracked changes": .leftOut, "Endnotes": .approximated])
        #expect(document.comments.map(\.blocks) == [[.paragraph([t("Kommentar")])]])
    }

    @Test func readsCommentsWithAuthorDateAndTheTextTheyReferTo() throws {
        let comments = """
            <w:comment w:id="3" w:author="Ada Lovelace" w:initials="AL" w:date="2026-03-01T10:15:00Z">\
            <w:p>\(r("Bitte prüfen."))</w:p><w:p>\(r("Quelle?", "<w:b/>"))</w:p></w:comment>
            <w:comment w:id="4" w:author="">\(p(r("Punkt")))</w:comment>
            """
        let body =
            p(
                r("Vor ") + #"<w:commentRangeStart w:id="3"/>"# + r("markiert") + "<w:r><w:tab/></w:r>")
            + p(r("weiter") + #"<w:commentRangeEnd w:id="3"/><w:r><w:commentReference w:id="3"/></w:r>"# + r(" Ende"))
            + p(r("Hier") + #"<w:r><w:commentReference w:id="4"/></w:r>"#)
        let document = try DocxReader.read(docx(body, comments: comments))
        #expect(
            document.blocks == [
                .paragraph([t("Vor markiert")]),
                .paragraph([t("weiter"), .comment(id: "3"), t(" Ende")]),
                .paragraph([t("Hier"), .comment(id: "4")]),
            ])
        #expect(
            document.comments == [
                ImportedComment(
                    id: "3", author: "Ada Lovelace", initials: "AL", date: Date(timeIntervalSince1970: 1_772_360_100),
                    anchorText: "markiert weiter",
                    blocks: [.paragraph([t("Bitte prüfen.")]), .paragraph([t("Quelle?", .bold)])]),
                ImportedComment(id: "4", blocks: [.paragraph([t("Punkt")])]),
            ])
        #expect(document.notes.isEmpty)
    }

    @Test func readsContentControlsAsFormFields() throws {
        let prompt =
            #"<w:sdtContent><w:r><w:rPr><w:rStyle w:val="PlaceholderText"/></w:rPr><w:t>Name eingeben</w:t></w:r></w:sdtContent>"#
        let body = [
            p(
                r("Name: ")
                    + #"<w:sdt><w:sdtPr><w:alias w:val="Kundenname"/><w:tag w:val="customer"/><w:showingPlcHdr/><w:text/></w:sdtPr>\#(prompt)</w:sdt>"#
            ),
            p(
                r("Datum: ")
                    + #"<w:sdt><w:sdtPr><w:tag w:val="date"/><w:date w:fullDate="2026-12-19T00:00:00Z"/></w:sdtPr><w:sdtContent>\#(r("19.12.2026"))</w:sdtContent></w:sdt>"#
                    + #"<w:sdt><w:sdtPr><w14:checkbox xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"><w14:checked w14:val="1"/></w14:checkbox></w:sdtPr><w:sdtContent>\#(r("☒"))</w:sdtContent></w:sdt>"#
            ),
            #"<w:sdt><w:sdtPr><w:alias w:val="Status"/><w:showingPlcHdr/><w:dropDownList><w:listItem w:displayText="Offen" w:value="open"/><w:listItem w:value="done"/></w:dropDownList></w:sdtPr><w:sdtContent>\#(p(r("Wählen Sie ein Element aus.")))</w:sdtContent></w:sdt>"#,
            #"<w:sdt><w:sdtPr><w:docPartObj><w:docPartGallery w:val="Table of Contents"/></w:docPartObj></w:sdtPr><w:sdtContent>\#(p(r("Inhalt")))</w:sdtContent></w:sdt>"#,
            #"<w:sdt><w:sdtContent>\#(p(r("Freitext")))</w:sdtContent></w:sdt>"#,
        ].joined()
        let document = try DocxReader.read(docx(body))
        let name = ImportedField(kind: .text, title: "Kundenname", tag: "customer", placeholder: "Name eingeben")
        let status = ImportedField(
            kind: .dropDown, title: "Status", placeholder: "Wählen Sie ein Element aus.", options: ["Offen", "done"])
        #expect(
            document.blocks == [
                .paragraph([t("Name: "), .field(name)]),
                .paragraph([t("Datum: 19.12.2026☒")]),
                .paragraph([.field(status)]),
                .paragraph([t("Inhalt")]),
                .paragraph([t("Freitext")]),
            ])
        #expect(
            document.fields == [
                name,
                ImportedField(kind: .date, tag: "date", value: "19.12.2026"),
                ImportedField(kind: .checkbox, value: "☒", isChecked: true),
                status,
                ImportedField(kind: .richText, value: "Freitext"),
            ])
    }

    @Test func keepsListMarkersAndStartNumbers() throws {
        let numbering = """
            <w:numbering \(w)>
              <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="3"/><w:numFmt w:val="lowerRoman"/></w:lvl><w:lvl w:ilvl="1"><w:numFmt w:val="upperLetter"/></w:lvl></w:abstractNum>
              <w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
              <w:abstractNum w:abstractNumId="3"><w:lvl w:ilvl="0"><w:numFmt w:val="chineseCounting"/></w:lvl></w:abstractNum>
              <w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>
              <w:num w:numId="2"><w:abstractNumId w:val="2"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="5"/></w:lvlOverride></w:num>
              <w:num w:numId="3"><w:abstractNumId w:val="3"/></w:num>
            </w:numbering>
            """
        let item = { (text: String, numID: Int, level: Int) in
            p(r(text), properties: #"<w:numPr><w:ilvl w:val="\#(level)"/><w:numId w:val="\#(numID)"/></w:numPr>"#)
        }
        let body = [
            item("drei", 1, 0), item("A", 1, 1), item("vier", 1, 0), p(r("–")), item("fünf", 2, 0), p(r("–")),
            item("eins", 3, 0),
        ].joined()
        let document = try DocxReader.read(docx(body, numbering: numbering))
        #expect(
            document.blocks == [
                .list(
                    ordered: true,
                    items: [
                        [
                            .paragraph([t("drei")]),
                            .list(
                                ordered: true, items: [[.paragraph([t("A")])]], marker: ImportedListMarker(.upperAlpha)),
                        ],
                        [.paragraph([t("vier")])],
                    ], marker: ImportedListMarker(.lowerRoman, start: 3)),
                .paragraph([t("–")]),
                .list(
                    ordered: true, items: [[.paragraph([t("fünf")])]], marker: ImportedListMarker(.decimal, start: 5)),
                .paragraph([t("–")]),
                .list(ordered: true, items: [[.paragraph([t("eins")])]]),
            ])
        #expect(
            document.notes == [
                ImportNote(
                    feature: "List numbering", message: "1 list level(s) with another numbering style became 1, 2, 3.",
                    disposition: .approximated)
            ])
    }

    @Test func groupsQuotesCodeAndSplitsAtPageBreaks() throws {
        let body = [
            p(r("Zitat eins"), style: "Quote"), p(r("Zitat zwei"), style: "Quote"),
            p(r("let x = 1"), style: "Code"), p(r("print(x)"), style: "Code"),
            p(r("Vorher") + #"<w:r><w:br w:type="page"/></w:r>"# + r("Nachher")),
            p(r("Neue Seite"), properties: "<w:pageBreakBefore/>"),
        ].joined()
        let document = try DocxReader.read(docx(body))
        #expect(
            document.blocks == [
                .quote([.paragraph([t("Zitat eins")]), .paragraph([t("Zitat zwei")])]),
                .code("let x = 1\nprint(x)"),
                .paragraph([t("Vorher")]), .pageBreak, .paragraph([t("Nachher")]),
                .pageBreak, .paragraph([t("Neue Seite")]),
            ])
    }

    @Test func convertsOfficeMathToLaTeX() throws {
        let fraction = "<m:f><m:num><m:r><m:t>a</m:t></m:r></m:num><m:den><m:r><m:t>b</m:t></m:r></m:den></m:f>"
        let power = "<m:sSup><m:e><m:r><m:t>x</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup>"
        let integral = """
            <m:nary><m:naryPr><m:chr m:val="∑"/></m:naryPr><m:sub><m:r><m:t>i=1</m:t></m:r></m:sub>\
            <m:sup><m:r><m:t>n</m:t></m:r></m:sup><m:e><m:r><m:t>i</m:t></m:r></m:e></m:nary>
            """
        let root =
            "<m:rad><m:radPr><m:degHide m:val=\"1\"/></m:radPr><m:deg/><m:e><m:r><m:t>y</m:t></m:r></m:e></m:rad>"
        let parens = "<m:d><m:e><m:r><m:t>a+b</m:t></m:r></m:e></m:d>"
        let function =
            "<m:func><m:fName><m:r><m:rPr><m:sty m:val=\"p\"/></m:rPr><m:t>sin</m:t></m:r></m:fName><m:e><m:r><m:t>x</m:t></m:r></m:e></m:func>"
        let matrix =
            "<m:m><m:mr><m:e><m:r><m:t>1</m:t></m:r></m:e><m:e><m:r><m:t>0</m:t></m:r></m:e></m:mr><m:mr><m:e><m:r><m:t>0</m:t></m:r></m:e><m:e><m:r><m:t>1</m:t></m:r></m:e></m:mr></m:m>"
        let body = [
            p(r("Es gilt ") + "<m:oMath>\(fraction)\(power)</m:oMath>" + r(".")),
            p("<m:oMathPara><m:oMath>\(integral)</m:oMath></m:oMathPara>"),
            p("<m:oMathPara><m:oMath>\(root)\(parens)\(function)\(matrix)</m:oMath></m:oMathPara>"),
        ].joined()
        let document = try DocxReader.read(docx(body))
        #expect(
            document.blocks == [
                .paragraph([t("Es gilt "), .math(latex: "\\frac{a}{b}x^{2}"), t(".")]),
                .math(latex: "\\sum_{i=1}^{n}{i}"),
                .math(
                    latex:
                        "\\sqrt{y}\\left(a+b\\right)\\sin {x}\\begin{matrix}1 & 0 \\\\ 0 & 1\\end{matrix}"),
            ])
    }

    @Test func readsDocumentProperties() throws {
        let core = """
            <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Offizieller Titel</dc:title><dc:creator>Ada; Grace</dc:creator></cp:coreProperties>
            """
        let document = try DocxReader.read(docx(p(r("Text"), style: "Title"), core: core))
        #expect(document.title == "Offizieller Titel")
        #expect(document.authors == ["Ada", "Grace"])
    }

    @Test func rejectsWhatIsNotAWordDocument() throws {
        #expect(throws: DocxReader.Error.self) { try DocxReader.read(Data("nope".utf8)) }
        let empty = try ZipArchive.write([.file("readme.txt", Data("x".utf8))])
        #expect(throws: DocxReader.Error.self) { try DocxReader.read(empty) }
    }
    @Test func readsDocumentWrittenByPythonDocx() throws {
        // Generated with python-docx from its default template, so the styles,
        // numbering and properties are those of a real Word template.
        let url = try #require(
            Bundle.module.url(forResource: "python-docx", withExtension: "docx", subdirectory: "Fixtures"))
        let document = try DocxReader.read(contentsOf: url)
        #expect(document.title == "Testbericht")
        #expect(document.notes.isEmpty)
        let paragraph = { (text: String) in ImportedBlock.paragraph([t(text)], alignment: .start) }
        #expect(
            document.blocks == [
                .title([t("Testbericht")]),
                .heading(level: 1, [t("Einleitung")]),
                .paragraph(
                    [t("Ein Absatz mit "), t("fett", .bold), t(" und "), t("kursiv", .italic), t(".")],
                    alignment: .start),
                .list(ordered: false, items: [[paragraph("Erster Punkt")], [paragraph("Zweiter Punkt")]]),
                .list(ordered: true, items: [[paragraph("Nummer eins")]]),
                .quote([paragraph("Ein Zitat")]),
                .table(
                    ImportedTable(
                        rows: [
                            [ImportedCell(blocks: [paragraph("A")]), ImportedCell(blocks: [paragraph("B")])],
                            [ImportedCell(blocks: [paragraph("1")]), ImportedCell(blocks: [paragraph("2")])],
                        ],
                        headerRows: 0,
                        columnCount: 2
                    )),
                .pageBreak,
                .heading(level: 2, [t("Schluss")]),
            ])
    }
}
