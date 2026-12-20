import Foundation
import ProjectArchive

/// Reads Word documents (`.docx`, Office Open XML) as an
/// ``ImportedDocument``.
///
/// It keeps what carries meaning: headings (from outline levels and the
/// built-in heading styles), the title, paragraphs with alignment, quotes
/// and code by style, bulleted and numbered lists with their levels, tables
/// with merged cells, bold, italic, underline, strikethrough, superscript,
/// subscript, small caps and monospace, links and bookmarks, pictures with
/// their size and description, footnotes and endnotes, page breaks and
/// formulas (Office Math, converted to LaTeX). List markers keep their
/// numbering style and start number. Comments are kept with their author,
/// date and the text they refer to (``ImportedDocument/comments``), and
/// content controls become form fields (``ImportedDocument/fields``); a
/// field that still shows its prompt is an ``ImportedInline/field(_:)``
/// instead of the prompt text. Tracked changes are read as accepted.
/// Headers, footers, text boxes and page layout are left out and listed in
/// ``ImportedDocument/notes``.
///
/// Reading is in memory and needs no other app, so it works in the App
/// Sandbox, on iPad and on Linux.
public enum DocxReader {
    /// Why a document couldn't be read.
    public enum Error: Swift.Error, Sendable, Equatable, CustomStringConvertible {
        /// The file isn't a Word document, or it is damaged.
        case invalidPackage(String)

        public var description: String {
            switch self {
            case .invalidPackage(let detail): "The file isn’t a readable Word document: \(detail)"
            }
        }
    }

    /// Reads a `.docx` file's bytes.
    public static func read(_ data: Data, limits: ZipArchive.Limits = .default) throws -> ImportedDocument {
        let entries: [ZipArchive.Entry]
        do {
            entries = try ZipArchive.read(data, limits: limits)
        } catch {
            throw Error.invalidPackage(String(describing: error))
        }
        var parts: [String: Data] = [:]
        for entry in entries where !entry.isDirectory { parts[entry.path] = entry.data }
        var reader = Reader(parts: parts)
        return try reader.read()
    }

    /// Reads a `.docx` file.
    public static func read(contentsOf url: URL) throws -> ImportedDocument {
        try read(Data(contentsOf: url))
    }
}

// MARK: - Reader

private struct Style {
    var name: String
    var basedOn: String?
    var outlineLevel: Int?
    var numbering: (id: String, level: Int)?
    var monospace: Bool
}

/// A paragraph before lists, quotes and code are grouped.
private struct Paragraph {
    enum Kind {
        case body
        case heading(Int)
        case title, quote, code
    }
    var kind: Kind
    var inlines: [ImportedInline]
    var alignment: ImportedAlignment
    var list: (id: String, level: Int, marker: ImportedListMarker)?
    /// Display formulas that make up the whole paragraph.
    var displayMath: [String]
}

private enum Piece {
    case inline(ImportedInline)
    case pageBreak
    case displayMath(String)
}

private struct Reader {
    let parts: [String: Data]
    var styles: [String: Style] = [:]
    /// The marker of each list level, by numbering instance.
    var numbering: [String: [Int: ImportedListMarker]] = [:]
    var media: [String: ImportedMedia] = [:]
    var footnotes: [String: [ImportedBlock]] = [:]
    var endnotes: [String: [ImportedBlock]] = [:]
    var counts: [String: Int] = [:]
    var comments: [ImportedComment] = []
    /// The comments whose range is open, collecting the text they refer to.
    var openComments: Set<String> = []
    var placedComments: Set<String> = []
    var fields: [ImportedField] = []
    /// The relationships of the part being read, by id.
    var relationships: [String: (target: String, external: Bool)] = [:]
    var partFolder = "word"
    var title: String?

    init(parts: [String: Data]) {
        self.parts = parts
    }

    mutating func read() throws -> ImportedDocument {
        let main = try mainDocumentPath()
        partFolder = (main as NSString).deletingLastPathComponent
        readStyles()
        readNumbering()
        readComments()
        footnotes = readNotes(part: partFolder + "/footnotes.xml", element: "footnote")
        endnotes = readNotes(part: partFolder + "/endnotes.xml", element: "endnote")
        relationships = readRelationships(of: main)
        guard let data = parts[main] else { throw DocxReader.Error.invalidPackage("\(main) is missing") }
        let root = try XMLNode.parse(data)
        guard let body = root.child("body") else { throw DocxReader.Error.invalidPackage("the document has no body") }
        let blocks = readBlocks(body)

        counts["unplacedComment"] = comments.filter { !placedComments.contains($0.id) }.count
        var notes: [ImportNote] = []
        if parts.keys.contains(where: { $0.hasPrefix(partFolder + "/header") || $0.hasPrefix(partFolder + "/footer") })
        {
            notes.append(
                ImportNote(
                    feature: "Headers and footers", message: "Headers and footers were left out.",
                    disposition: .leftOut))
        }
        let messages: [(String, String, String, ImportNote.Disposition)] = [
            ("deleted", "Tracked changes", "%d tracked deletion(s) were dropped; insertions were kept.", .leftOut),
            ("endnote", "Endnotes", "%d endnote(s) became footnotes.", .approximated),
            (
                "numberFormat", "List numbering", "%d list level(s) with another numbering style became 1, 2, 3.",
                .approximated
            ),
            ("unplacedComment", "Comments", "%d comment(s) had no place in the text.", .keptAsMetadata),
            ("textbox", "Text boxes", "%d text box(es) and shape(s) were left out.", .unsupported),
            ("object", "Embedded objects", "%d embedded object(s), such as charts, were left out.", .unsupported),
            ("externalImage", "Linked pictures", "%d linked picture(s) outside the document were left out.", .leftOut),
            ("symbol", "Symbols", "%d symbol character(s) from symbol fonts were left out.", .unsupported),
        ]
        for (key, feature, format, disposition) in messages {
            if let count = counts[key], count > 0 {
                notes.append(
                    ImportNote(feature: feature, message: String(format: format, count), disposition: disposition))
            }
        }
        let properties = parts["docProps/core.xml"].flatMap { try? XMLNode.parse($0) }
        let coreTitle = properties?.child("title")?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let authors =
            properties?.child("creator")?.text
            .split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        return ImportedDocument(
            title: coreTitle?.isEmpty == false ? coreTitle : title, authors: authors, blocks: blocks, media: media,
            notes: notes, comments: comments, fields: fields)
    }

    // MARK: Package

    func mainDocumentPath() throws -> String {
        if let rels = parts["_rels/.rels"].flatMap({ try? XMLNode.parse($0) }) {
            for relationship in rels.children("Relationship")
            where relationship.attribute("Type")?.hasSuffix("/officeDocument") == true {
                if let target = relationship.attribute("Target") {
                    return target.hasPrefix("/") ? String(target.dropFirst()) : target
                }
            }
        }
        if parts["word/document.xml"] != nil { return "word/document.xml" }
        throw DocxReader.Error.invalidPackage("no main document")
    }

    func readRelationships(of part: String) -> [String: (target: String, external: Bool)] {
        let folder = (part as NSString).deletingLastPathComponent
        let name = (part as NSString).lastPathComponent
        guard let data = parts[folder + "/_rels/" + name + ".rels"], let root = try? XMLNode.parse(data) else {
            return [:]
        }
        var result: [String: (String, Bool)] = [:]
        for relationship in root.children("Relationship") {
            guard let id = relationship.attribute("Id"), let target = relationship.attribute("Target") else { continue }
            result[id] = (target, relationship.attribute("TargetMode") == "External")
        }
        return result
    }

    /// A part path for a relationship target, relative to the part folder.
    func resolve(_ target: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var components = partFolder.split(separator: "/").map(String.init)
        for component in target.split(separator: "/") {
            if component == ".." {
                _ = components.popLast()
            } else if component != "." {
                components.append(String(component))
            }
        }
        return components.joined(separator: "/")
    }

    // MARK: Styles and numbering

    mutating func readStyles() {
        guard let data = parts[partFolder + "/styles.xml"], let root = try? XMLNode.parse(data) else { return }
        for style in root.children("style") {
            guard let id = style.attribute("styleId") else { continue }
            let paragraph = style.child("pPr")
            let numbering = paragraph?.child("numPr").flatMap { numPr -> (String, Int)? in
                guard let id = numPr.value(of: "numId") else { return nil }
                return (id, Int(numPr.value(of: "ilvl") ?? "0") ?? 0)
            }
            let fonts = style.child("rPr")?.child("rFonts")
            styles[id] = Style(
                name: style.value(of: "name") ?? id, basedOn: style.value(of: "basedOn"),
                outlineLevel: paragraph?.value(of: "outlineLvl").flatMap(Int.init), numbering: numbering,
                monospace: Self.isMonospace(fonts?.attribute("ascii") ?? fonts?.attribute("hAnsi")))
        }
    }

    mutating func readNumbering() {
        guard let data = parts[partFolder + "/numbering.xml"], let root = try? XMLNode.parse(data) else { return }
        var abstract: [String: [Int: ImportedListMarker]] = [:]
        for definition in root.children("abstractNum") {
            guard let id = definition.attribute("abstractNumId") else { continue }
            var levels: [Int: ImportedListMarker] = [:]
            for level in definition.children("lvl") {
                levels[Int(level.attribute("ilvl") ?? "0") ?? 0] = marker(level)
            }
            abstract[id] = levels
        }
        for instance in root.children("num") {
            guard let id = instance.attribute("numId"), let abstractID = instance.value(of: "abstractNumId") else {
                continue
            }
            var levels = abstract[abstractID] ?? [:]
            for override in instance.children("lvlOverride") {
                let index = Int(override.attribute("ilvl") ?? "0") ?? 0
                if let level = override.child("lvl") { levels[index] = marker(level) }
                if let start = override.value(of: "startOverride").flatMap(Int.init) {
                    levels[index, default: ImportedListMarker(.decimal)].start = start
                }
            }
            numbering[id] = levels
        }
    }

    /// The marker of a `w:lvl`. Numbering styles a list can't show, such
    /// as spelled-out or East Asian numbers, become decimal and are counted.
    mutating func marker(_ level: XMLNode) -> ImportedListMarker {
        let style: ImportedListMarker.Style
        switch level.value(of: "numFmt") ?? "decimal" {
        case "bullet": style = .bullet
        case "none": style = .none
        case "decimal", "decimalZero": style = .decimal
        case "lowerLetter": style = .lowerAlpha
        case "upperLetter": style = .upperAlpha
        case "lowerRoman": style = .lowerRoman
        case "upperRoman": style = .upperRoman
        default:
            style = .decimal
            counts["numberFormat", default: 0] += 1
        }
        return ImportedListMarker(style, start: level.value(of: "start").flatMap(Int.init) ?? 1)
    }

    /// A style and the styles it is based on, nearest first.
    func chain(_ id: String?) -> [Style] {
        var result: [Style] = []
        var next = id
        var seen = Set<String>()
        while let current = next, seen.insert(current).inserted, let style = styles[current] {
            result.append(style)
            next = style.basedOn
        }
        return result
    }

    static func isMonospace(_ font: String?) -> Bool {
        guard let font = font?.lowercased() else { return false }
        return ["courier", "consolas", "menlo", "monaco", "mono", "lucida console", "source code"].contains {
            font.contains($0)
        }
    }

    // MARK: Comments

    mutating func readComments() {
        let part = partFolder + "/comments.xml"
        guard let data = parts[part], let root = try? XMLNode.parse(data) else { return }
        let saved = relationships
        relationships = readRelationships(of: part)
        defer { relationships = saved }
        let dates = ISO8601DateFormatter()
        for comment in root.children("comment") {
            guard let id = comment.attribute("id") else { continue }
            comments.append(
                ImportedComment(
                    id: id, author: comment.attribute("author").flatMap { $0.isEmpty ? nil : $0 },
                    initials: comment.attribute("initials").flatMap { $0.isEmpty ? nil : $0 },
                    date: comment.attribute("date").flatMap { dates.date(from: $0) }, blocks: readBlocks(comment)))
        }
    }

    /// Opens or closes a comment range, or does nothing for other elements.
    mutating func commentRange(_ element: XMLNode) -> Bool {
        guard let id = element.attribute("id") else { return false }
        switch element.name {
        case "commentRangeStart": openComments.insert(id)
        case "commentRangeEnd": openComments.remove(id)
        default: return false
        }
        return true
    }

    /// Adds visible text to the comments whose range is open.
    mutating func anchor(_ text: String) {
        guard !openComments.isEmpty else { return }
        for index in comments.indices where openComments.contains(comments[index].id) {
            comments[index].anchorText += text
        }
    }

    // MARK: Form fields

    /// The field a content control (`w:sdt`) stands for, or `nil` for
    /// controls that only group content, such as a table of contents.
    static func field(_ control: XMLNode) -> (field: ImportedField, showsPrompt: Bool)? {
        let properties = control.child("sdtPr")
        let kind: ImportedField.Kind
        var options: [String] = []
        var isChecked: Bool?
        if let properties {
            if properties.child("docPartObj") != nil || properties.child("group") != nil
                || properties.child("citation") != nil || properties.child("bibliography") != nil
                || properties.child("equation") != nil
            {
                return nil
            }
            if let checkbox = properties.child("checkbox") {
                kind = .checkbox
                isChecked = checkbox.isOn("checked") ?? false
            } else if let list = properties.child("dropDownList") ?? properties.child("comboBox") {
                kind = list.name == "comboBox" ? .comboBox : .dropDown
                options = list.children("listItem").compactMap { $0.attribute("displayText") ?? $0.attribute("value") }
            } else if properties.child("date") != nil {
                kind = .date
            } else if properties.child("picture") != nil {
                kind = .picture
            } else if properties.child("text") != nil {
                kind = .text
            } else if properties.child("richText") != nil || !properties.elements.contains(where: Self.isTypeElement) {
                kind = .richText
            } else {
                kind = .other
            }
        } else {
            kind = .richText
        }
        let showsPrompt = properties?.isOn("showingPlcHdr") == true
        let content = control.child("sdtContent").map { $0.descendants("t").map(\.text).joined() } ?? ""
        let field = ImportedField(
            kind: kind, title: properties?.value(of: "alias").flatMap { $0.isEmpty ? nil : $0 },
            tag: properties?.value(of: "tag").flatMap { $0.isEmpty ? nil : $0 },
            placeholder: showsPrompt && !content.isEmpty ? content : nil, value: showsPrompt ? nil : content,
            isChecked: isChecked, options: options)
        return (field, showsPrompt)
    }

    /// Whether an `w:sdtPr` child names the kind of control.
    static func isTypeElement(_ node: XMLNode) -> Bool {
        [
            "text", "richText", "date", "dropDownList", "comboBox", "checkbox", "picture", "docPartList", "docPartObj",
            "group", "citation", "bibliography", "equation",
        ].contains(node.name)
    }

    // MARK: Notes

    mutating func readNotes(part: String, element: String) -> [String: [ImportedBlock]] {
        guard let data = parts[part], let root = try? XMLNode.parse(data) else { return [:] }
        let saved = relationships
        relationships = readRelationships(of: part)
        defer { relationships = saved }
        var result: [String: [ImportedBlock]] = [:]
        for note in root.children(element) {
            guard let id = note.attribute("id"), note.attribute("type") == nil || note.attribute("type") == "normal"
            else { continue }
            result[id] = readBlocks(note)
        }
        return result
    }

    // MARK: Blocks

    mutating func readBlocks(_ container: XMLNode) -> [ImportedBlock] {
        var paragraphs: [Either] = []
        for element in container.elements {
            switch element.name {
            case "p":
                paragraphs += readParagraph(element)
            case "tbl":
                paragraphs.append(.block(.table(readTable(element))))
            case "sdt":
                let field = Self.field(element)
                if let field { fields.append(field.field) }
                if let field, field.showsPrompt {
                    paragraphs.append(.block(.paragraph([.field(field.field)])))
                } else if let content = element.child("sdtContent") {
                    paragraphs += readBlocks(content).map(Either.block)
                }
            case "customXml", "ins", "moveTo":
                paragraphs += readBlocks(element).map(Either.block)
            case "commentRangeStart", "commentRangeEnd":
                _ = commentRange(element)
            case "del", "moveFrom":
                counts["deleted", default: 0] += 1
            default:
                continue
            }
        }
        return group(paragraphs)
    }

    enum Either {
        case paragraph(Paragraph)
        case block(ImportedBlock)
    }

    /// One `w:p`, split at page breaks.
    mutating func readParagraph(_ node: XMLNode) -> [Either] {
        let properties = node.child("pPr")
        let styleID = properties?.value(of: "pStyle")
        let styleChain = chain(styleID)
        let names = styleChain.map { $0.name.lowercased() }

        var kind = Paragraph.Kind.body
        let outline =
            properties?.value(of: "outlineLvl").flatMap(Int.init)
            ?? styleChain.lazy.compactMap(\.outlineLevel).first
        if let outline, outline < 9 {
            kind = .heading(outline + 1)
        } else if let level = names.lazy.compactMap(Self.headingLevel).first {
            kind = .heading(level)
        } else if names.first == "title" {
            kind = .title
        } else if names.contains(where: { $0.contains("quote") }) {
            kind = .quote
        } else if names.contains(where: { $0.contains("code") || $0 == "html preformatted" || $0 == "plain text" }) {
            kind = .code
        }

        var list: (String, Int, ImportedListMarker)?
        let numPr = properties?.child("numPr")
        let numberingID = numPr?.value(of: "numId") ?? styleChain.lazy.compactMap(\.numbering?.id).first
        if let numberingID, numberingID != "0", case .body = kind {
            let level =
                numPr?.value(of: "ilvl").flatMap(Int.init) ?? styleChain.lazy.compactMap(\.numbering?.level).first ?? 0
            list = (numberingID, level, numbering[numberingID]?[level] ?? ImportedListMarker(.bullet))
        }

        let alignment: ImportedAlignment =
            switch properties?.value(of: "jc") {
            case "center": .center
            case "right", "end": .end
            case "both", "distribute": .justified
            default: .start
            }

        let monospace = styleChain.contains(where: \.monospace)
        var pieces: [Piece] = []
        readInline(node, style: monospace ? .monospace : [], into: &pieces)

        var result: [Either] = []
        if properties?.isOn("pageBreakBefore") == true { result.append(.block(.pageBreak)) }
        var current: [ImportedInline] = []
        var math: [String] = []
        func flush(_ result: inout [Either]) {
            let trimmed = Self.trimmed(current)
            if !trimmed.isEmpty || !math.isEmpty {
                result.append(
                    .paragraph(
                        Paragraph(
                            kind: kind, inlines: trimmed, alignment: alignment, list: list.map { ($0.0, $0.1, $0.2) },
                            displayMath: trimmed.isEmpty ? math : [])))
                if !trimmed.isEmpty { result += math.map { .block(.math(latex: $0)) } }
            }
            current = []
            math = []
        }
        for piece in pieces {
            switch piece {
            case .inline(let inline): current.append(inline)
            case .displayMath(let latex): math.append(latex)
            case .pageBreak:
                flush(&result)
                result.append(.block(.pageBreak))
            }
        }
        flush(&result)
        if case .title = kind, title == nil, let first = result.first, case .paragraph(let paragraph) = first {
            title = Self.plainText(paragraph.inlines)
        }
        return result
    }

    static func headingLevel(_ styleName: String) -> Int? {
        let prefix = "heading "
        guard styleName.hasPrefix(prefix), let level = Int(styleName.dropFirst(prefix.count)), (1...9).contains(level)
        else { return nil }
        return level
    }

    // MARK: Inline content

    mutating func readInline(_ node: XMLNode, style: ImportedTextStyle, into pieces: inout [Piece]) {
        for element in node.elements {
            switch element.name {
            case "r":
                readRun(element, style: style, into: &pieces)
            case "hyperlink":
                var inner: [Piece] = []
                readInline(element, style: style, into: &inner)
                let content = inner.compactMap { if case .inline(let inline) = $0 { inline } else { nil } }
                let target: ImportedLinkTarget? =
                    if let id = element.attribute("id"), let relationship = relationships[id] {
                        .url(relationship.target)
                    } else if let anchor = element.attribute("anchor") {
                        .bookmark(anchor)
                    } else { nil }
                if let target, !content.isEmpty {
                    pieces.append(.inline(.link(target, content)))
                } else {
                    pieces += content.map(Piece.inline)
                }
            case "bookmarkStart":
                if let name = element.attribute("name"), name != "_GoBack" { pieces.append(.inline(.bookmark(name))) }
            case "ins", "moveTo", "smartTag", "customXml", "fldSimple", "dir", "bdo":
                readInline(element, style: style, into: &pieces)
            case "sdt":
                let field = Self.field(element)
                if let field { fields.append(field.field) }
                if let field, field.showsPrompt {
                    pieces.append(.inline(.field(field.field)))
                } else if let content = element.child("sdtContent") {
                    readInline(content, style: style, into: &pieces)
                }
            case "commentRangeStart", "commentRangeEnd":
                _ = commentRange(element)
            case "del", "moveFrom":
                counts["deleted", default: 0] += 1
            case "oMath":
                pieces.append(.inline(.math(latex: OMMLToLaTeX.convert(element))))
            case "oMathPara":
                for math in element.children("oMath") { pieces.append(.displayMath(OMMLToLaTeX.convert(math))) }
            default:
                continue
            }
        }
    }

    mutating func readRun(_ run: XMLNode, style inherited: ImportedTextStyle, into pieces: inout [Piece]) {
        let style = runStyle(run.child("rPr"), inherited: inherited)
        for element in run.elements {
            switch element.name {
            case "t":
                anchor(element.text)
                pieces.append(.inline(.text(element.text, style)))
            case "tab", "ptab":
                anchor(" ")
                pieces.append(.inline(.text(" ", style)))
            case "commentReference":
                if let id = element.attribute("id"), comments.contains(where: { $0.id == id }) {
                    placedComments.insert(id)
                    pieces.append(.inline(.comment(id: id)))
                }
            case "br":
                if element.attribute("type") == "page" {
                    pieces.append(.pageBreak)
                } else if element.attribute("type") != "column" {
                    pieces.append(.inline(.lineBreak))
                }
            case "cr":
                pieces.append(.inline(.lineBreak))
            case "noBreakHyphen":
                pieces.append(.inline(.text("\u{2011}", style)))
            case "sym":
                counts["symbol", default: 0] += 1
            case "drawing":
                if element.descendant("txbx") != nil || element.descendant("wsp") != nil,
                    element.descendant("blip") == nil
                {
                    counts["textbox", default: 0] += 1
                } else if let image = drawing(element) {
                    pieces.append(.inline(.image(image)))
                }
            case "pict":
                if let image = vmlImage(element) {
                    pieces.append(.inline(.image(image)))
                } else {
                    counts["textbox", default: 0] += 1
                }
            case "object":
                if let image = vmlImage(element) {
                    pieces.append(.inline(.image(image)))
                } else {
                    counts["object", default: 0] += 1
                }
            case "footnoteReference":
                if let id = element.attribute("id"), let note = footnotes[id] {
                    pieces.append(.inline(.footnote(note)))
                }
            case "endnoteReference":
                if let id = element.attribute("id"), let note = endnotes[id] {
                    counts["endnote", default: 0] += 1
                    pieces.append(.inline(.footnote(note)))
                }
            case "AlternateContent":
                // The modern picture if it has one, else the fallback, which
                // older readers understand (VML).
                let choice = element.children("Choice").first { $0.descendant("blip") != nil }
                if let branch = choice ?? element.child("Fallback") {
                    readRun(branch, style: style, into: &pieces)
                }
            default:
                continue
            }
        }
    }

    func runStyle(_ properties: XMLNode?, inherited: ImportedTextStyle) -> ImportedTextStyle {
        var style = inherited
        guard let properties else { return style }
        let characterStyle = chain(properties.value(of: "rStyle"))
        if characterStyle.contains(where: { $0.monospace || $0.name.lowercased().contains("code") }) {
            style.insert(.monospace)
        }
        if characterStyle.contains(where: { ["strong"].contains($0.name.lowercased()) }) { style.insert(.bold) }
        if characterStyle.contains(where: { ["emphasis"].contains($0.name.lowercased()) }) { style.insert(.italic) }
        func apply(_ property: String, _ member: ImportedTextStyle) {
            if let on = properties.isOn(property) { if on { style.insert(member) } else { style.remove(member) } }
        }
        apply("b", .bold)
        apply("i", .italic)
        apply("strike", .strikethrough)
        apply("dstrike", .strikethrough)
        apply("smallCaps", .smallCaps)
        if let underline = properties.child("u") {
            if (underline.attribute("val") ?? "single") == "none" {
                style.remove(.underline)
            } else {
                style.insert(.underline)
            }
        }
        switch properties.value(of: "vertAlign") {
        case "superscript": style.insert(.superscript)
        case "subscript": style.insert(.subscript)
        case "baseline": style.subtract([.superscript, .subscript])
        default: break
        }
        if let fonts = properties.child("rFonts"),
            Self.isMonospace(fonts.attribute("ascii") ?? fonts.attribute("hAnsi"))
        {
            style.insert(.monospace)
        }
        return style
    }

    // MARK: Pictures

    mutating func drawing(_ node: XMLNode) -> ImportedImage? {
        let svg = node.descendant("svgBlip")?.attribute("embed")
        guard let id = svg ?? node.descendant("blip")?.attribute("embed") ?? node.descendant("blip")?.attribute("link")
        else { return nil }
        guard let mediaID = addMedia(relationship: id) else { return nil }
        let extent = node.descendant("extent")
        let properties = node.descendant("docPr")
        let alt =
            properties?.attribute("descr").flatMap { $0.isEmpty ? nil : $0 }
            ?? properties?.attribute("title").flatMap { $0.isEmpty ? nil : $0 }
        return ImportedImage(
            mediaID: mediaID, alt: alt, width: extent?.attribute("cx").flatMap(Double.init).map { $0 / 12_700 },
            height: extent?.attribute("cy").flatMap(Double.init).map { $0 / 12_700 })
    }

    mutating func vmlImage(_ node: XMLNode) -> ImportedImage? {
        guard let data = node.descendant("imagedata"), let id = data.attribute("id"),
            let mediaID = addMedia(relationship: id)
        else { return nil }
        return ImportedImage(mediaID: mediaID, alt: data.attribute("title"))
    }

    mutating func addMedia(relationship id: String) -> String? {
        guard let relationship = relationships[id] else { return nil }
        if relationship.external {
            counts["externalImage", default: 0] += 1
            return nil
        }
        let path = resolve(relationship.target)
        guard let data = parts[path] else { return nil }
        if media[path] == nil {
            media[path] = ImportedMedia(fileName: (path as NSString).lastPathComponent, data: data)
        }
        return path
    }

    // MARK: Tables

    mutating func readTable(_ node: XMLNode) -> ImportedTable {
        var rows: [[ImportedCell]] = []
        /// The open vertical merge per grid column: row and cell index.
        var merges: [Int: (row: Int, cell: Int)] = [:]
        var headerRows = 0
        var countingHeader = true
        var columnCount = node.child("tblGrid")?.children("gridCol").count ?? 0
        for row in node.children("tr") {
            let isHeader = row.child("trPr")?.isOn("tblHeader") == true
            if countingHeader, isHeader { headerRows += 1 } else { countingHeader = false }
            var cells: [ImportedCell] = []
            var column = row.child("trPr")?.value(of: "gridBefore").flatMap(Int.init) ?? 0
            for cell in cellNodes(row) {
                let properties = cell.child("tcPr")
                let span = max(1, properties?.value(of: "gridSpan").flatMap(Int.init) ?? 1)
                if let merge = properties?.child("vMerge"), merge.attribute("val") != "restart" {
                    if let open = merges[column] { rows[open.row][open.cell].rowSpan += 1 }
                    column += span
                    continue
                }
                if properties?.child("vMerge") != nil {
                    merges[column] = (rows.count, cells.count)
                } else {
                    merges[column] = nil
                }
                cells.append(ImportedCell(blocks: readBlocks(cell), columnSpan: span))
                column += span
            }
            columnCount = max(columnCount, column)
            rows.append(cells)
        }
        return ImportedTable(rows: rows, headerRows: headerRows, columnCount: max(columnCount, 1))
    }

    /// The cells of a row, including those inside content controls.
    func cellNodes(_ row: XMLNode) -> [XMLNode] {
        row.elements.flatMap { element -> [XMLNode] in
            switch element.name {
            case "tc": [element]
            case "sdt": element.child("sdtContent").map(cellNodes) ?? []
            case "customXml": cellNodes(element)
            default: []
            }
        }
    }

    // MARK: Grouping

    /// Turns paragraphs into blocks: lists by level, consecutive quotes and
    /// code into one block each.
    func group(_ items: [Either]) -> [ImportedBlock] {
        var blocks: [ImportedBlock] = []
        var index = 0
        while index < items.count {
            switch items[index] {
            case .block(let block):
                blocks.append(block)
                index += 1
            case .paragraph(let paragraph) where paragraph.list != nil:
                blocks.append(list(items, from: &index, level: paragraph.list!.level))
            case .paragraph(let paragraph):
                switch paragraph.kind {
                case .quote:
                    var quoted: [ImportedBlock] = []
                    while index < items.count, case .paragraph(let next) = items[index], case .quote = next.kind,
                        next.list == nil
                    {
                        quoted += Self.blocks(of: next)
                        index += 1
                    }
                    blocks.append(.quote(quoted))
                case .code:
                    var lines: [String] = []
                    while index < items.count, case .paragraph(let next) = items[index], case .code = next.kind,
                        next.list == nil
                    {
                        lines.append(Self.plainText(next.inlines, lineBreaks: true))
                        index += 1
                    }
                    blocks.append(.code(lines.joined(separator: "\n")))
                default:
                    blocks += Self.blocks(of: paragraph)
                    index += 1
                }
            }
        }
        return blocks
    }

    /// A list starting at `index` with items at `level`; deeper items nest.
    func list(_ items: [Either], from index: inout Int, level: Int) -> ImportedBlock {
        guard case .paragraph(let first) = items[index], let start = first.list else { return .pageBreak }
        var entries: [[ImportedBlock]] = []
        while index < items.count, case .paragraph(let paragraph) = items[index], let item = paragraph.list,
            item.level >= level
        {
            if item.level > level {
                let nested = list(items, from: &index, level: item.level)
                if entries.isEmpty { entries.append([]) }
                entries[entries.count - 1].append(nested)
                continue
            }
            if item.marker.isOrdered != start.marker.isOrdered
                || (item.id != start.id && level == 0 && !entries.isEmpty)
            {
                break
            }
            entries.append(Self.blocks(of: paragraph))
            index += 1
        }
        // Plain bullets and numbers from 1 are what `.automatic` means.
        let marker =
            start.marker == ImportedListMarker(.bullet) || start.marker == ImportedListMarker(.decimal)
            ? .automatic : start.marker
        return .list(ordered: start.marker.isOrdered, items: entries, marker: marker)
    }

    static func blocks(of paragraph: Paragraph) -> [ImportedBlock] {
        if paragraph.inlines.isEmpty { return paragraph.displayMath.map { .math(latex: $0) } }
        switch paragraph.kind {
        case .heading(let level): return [.heading(level: level, paragraph.inlines)]
        case .title: return [.title(paragraph.inlines)]
        default: return [.paragraph(paragraph.inlines, alignment: paragraph.alignment)]
        }
    }

    /// Inlines with adjacent text of the same style merged and outer
    /// whitespace removed; empty when there is nothing visible.
    static func trimmed(_ inlines: [ImportedInline]) -> [ImportedInline] {
        var merged: [ImportedInline] = []
        for inline in inlines {
            if case .text(let text, let style) = inline, case .text(let previous, let previousStyle)? = merged.last,
                previousStyle == style
            {
                merged[merged.count - 1] = .text(previous + text, style)
            } else {
                merged.append(inline)
            }
        }
        while case .lineBreak? = merged.last { merged.removeLast() }
        if case .text(let text, let style)? = merged.first {
            let trimmed = String(text.drop(while: \.isWhitespace))
            if trimmed.isEmpty { merged.removeFirst() } else { merged[0] = .text(trimmed, style) }
        }
        if case .text(let text, let style)? = merged.last {
            let trimmed = String(text.reversed().drop(while: \.isWhitespace).reversed())
            if trimmed.isEmpty { merged.removeLast() } else { merged[merged.count - 1] = .text(trimmed, style) }
        }
        let visible = merged.contains { inline in
            switch inline {
            case .bookmark, .comment: false
            default: true
            }
        }
        return visible ? merged : []
    }

    static func plainText(_ inlines: [ImportedInline], lineBreaks: Bool = false) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let text, _): text
            case .link(_, let children): plainText(children, lineBreaks: lineBreaks)
            case .lineBreak: lineBreaks ? "\n" : " "
            case .math(let latex): latex
            default: ""
            }
        }.joined()
    }
}

extension ImportedListMarker {
    /// Whether the items are numbered.
    var isOrdered: Bool { ![.bullet, .none].contains(style) }
}
