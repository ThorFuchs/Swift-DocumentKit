import Foundation

/// Reads LaTeX documents into ``ImportedDocument``.
///
/// The reader understands the LaTeX that most articles, theses and notes are
/// written in, without running TeX: sectioning, text styles, lists, tables
/// (`tabular` with `\multicolumn` and `\multirow`), figures with
/// `\includegraphics`, footnotes, links, labels and references, quotes,
/// verbatim code, theorem-like environments, and math, which stays LaTeX
/// for the app to convert. Macros from `\newcommand` and `\def` are expanded;
/// `\input` and `\include` read other files through `loadFile`. What it can't
/// carry over is listed in ``ImportedDocument/notes``.
public enum LaTeXReader {
    /// Reads LaTeX source.
    /// - Parameters:
    ///   - source: The main file's text.
    ///   - loadFile: Returns the bytes of a file the document refers to (by
    ///     `\input`, `\include` or `\includegraphics`), by its path as
    ///     written, or `nil` if it isn't available.
    public static func read(_ source: String, loadFile: (String) -> Data? = { _ in nil }) -> ImportedDocument {
        withoutActuallyEscaping(loadFile) { loadFile in
            let context = Context(loadFile: loadFile)
            let text = context.prepare(source)
            context.scanPreamble(text)
            var parser = Parser(text: context.body(of: text), context: context)
            let blocks = parser.blocks(until: .end)
            return ImportedDocument(
                title: context.title.map(plainText).flatMap { $0.isEmpty ? nil : $0 },
                authors: context.authors,
                blocks: blocks,
                media: context.media,
                notes: context.finalNotes())
        }
    }

    /// Reads the LaTeX file at `url`; files it refers to are read relative
    /// to its folder, never outside it.
    public static func read(contentsOf url: URL) throws -> ImportedDocument {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let source = String(decoding: data, as: UTF8.self)
        let base = url.deletingLastPathComponent().standardizedFileURL
        return read(source) { path in
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
            let file = base.appendingPathComponent(path).standardizedFileURL
            guard file.path.hasPrefix(base.path) else { return nil }
            return try? Data(contentsOf: file, options: .mappedIfSafe)
        }
    }

    /// The text of inline content, without styles.
    static func plainText(_ inlines: [ImportedInline]) -> String {
        var result = ""
        for inline in inlines {
            switch inline {
            case .text(let value, _): result += value
            case .link(_, let content): result += plainText(content)
            case .lineBreak: result += " "
            case .math(let latex): result += latex
            case .image, .footnote, .bookmark, .comment, .field: break
            }
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// MARK: - Context

/// What the parsers of one document share: macros, files, pictures, notes.
private final class Context {
    struct Macro {
        var parameters: Int
        var defaultArgument: String?
        var body: String
        /// The definition, for formulas that use the macro.
        var definition: String
    }

    let loadFile: (String) -> Data?
    var macros: [String: Macro] = [:]
    var macroOrder: [String] = []
    /// Theorem-like environments and their titles, from `\newtheorem`.
    var theorems: [String: String] = [:]
    var media: [String: ImportedMedia] = [:]
    var title: [ImportedInline]?
    var authors: [String] = []
    var german = false
    var hasChapters = false
    var expansions = 0
    var inclusions = 0
    private var notes: [String] = []
    var unknownCommands: [String] = []
    var unknownEnvironments: [String] = []

    init(loadFile: @escaping (String) -> Data?) {
        self.loadFile = loadFile
    }

    func note(_ message: String) {
        if !notes.contains(message) { notes.append(message) }
    }

    func finalNotes() -> [ImportNote] {
        var result = notes.map { ImportNote(feature: "latex", message: $0) }
        if !unknownCommands.isEmpty {
            let names = unknownCommands.prefix(12).map { "\\" + $0 }.joined(separator: ", ")
            let more = unknownCommands.count > 12 ? " and \(unknownCommands.count - 12) more" : ""
            result.append(
                ImportNote(
                    feature: "command", message: "Unknown commands were read as their text: \(names)\(more)."))
        }
        if !unknownEnvironments.isEmpty {
            let names = unknownEnvironments.joined(separator: ", ")
            result.append(
                ImportNote(
                    feature: "environment", message: "Unknown environments were read as plain text: \(names)."))
        }
        return result
    }

    func unknown(command name: String) {
        if !unknownCommands.contains(name) { unknownCommands.append(name) }
    }

    func unknown(environment name: String) {
        if !unknownEnvironments.contains(name) { unknownEnvironments.append(name) }
    }

    /// Line endings unified and comments removed, as TeX reads them: a
    /// comment also removes its line break and the next line's indentation,
    /// and an empty line always ends a paragraph. Verbatim environments are
    /// kept as they are.
    func prepare(_ source: String) -> String {
        let unified = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var result = ""
        var verbatim: String?
        var joinNext = false
        for line in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(line)
            if let name = verbatim {
                result += line + "\n"
                if line.contains("\\end{\(name)}") { verbatim = nil }
                continue
            }
            if joinNext { line = String(line.drop(while: { $0 == " " || $0 == "\t" })) }
            joinNext = false
            if let name = Self.verbatimEnvironments.first(where: { line.contains("\\begin{\($0)}") }),
                !line.contains("\\end{\(name)}")
            {
                verbatim = name
                result += line + "\n"
                continue
            }
            if line.allSatisfy({ $0 == " " || $0 == "\t" }) {
                result += "\n\n"
                continue
            }
            if let cut = Self.commentStart(in: line) {
                result += line[..<cut]
                joinNext = true
            } else {
                result += line + "\n"
            }
        }
        return result
    }

    static let verbatimEnvironments = ["verbatim", "verbatim*", "Verbatim", "lstlisting", "minted", "comment"]

    /// Where an unescaped `%` starts a comment.
    static func commentStart(in line: String) -> String.Index? {
        var backslashes = 0
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "%" && backslashes % 2 == 0 { return index }
            backslashes = character == "\\" ? backslashes + 1 : 0
            index = line.index(after: index)
        }
        return nil
    }

    /// Reads the definitions, title and authors before `\begin{document}`,
    /// and what the whole document needs to know (chapters, German).
    func scanPreamble(_ text: String) {
        let preamble: Substring
        if let start = text.range(of: "\\begin{document}") {
            preamble = text[..<start.lowerBound]
        } else {
            preamble = text[...]
        }
        let chapterClasses = ["book", "report", "scrbook", "scrreprt", "memoir"]
        hasChapters =
            text.contains("\\chapter")
            || chapterClasses.contains { preamble.contains("{\($0)}") && preamble.contains("\\documentclass") }
        german =
            preamble.contains("ngerman") || preamble.contains("{german}") || preamble.contains("german,")
            || preamble.contains(",german")
        var parser = Parser(text: String(preamble), context: self)
        parser.scanDefinitions()
    }

    /// The document body, or everything when there's no `document`
    /// environment (a fragment or an `\input` file).
    func body(of text: String) -> String {
        guard let start = text.range(of: "\\begin{document}") else { return text }
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\\end{document}")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    /// A file's text, for `\input`.
    func inputText(_ path: String) -> String? {
        inclusions += 1
        guard inclusions <= 64 else {
            note("Too many \\input files; the rest were left out.")
            return nil
        }
        let candidates = path.hasSuffix(".tex") ? [path] : [path + ".tex", path]
        for candidate in candidates {
            if let data = loadFile(candidate) { return prepare(String(decoding: data, as: UTF8.self)) }
        }
        note("The file “\(path)” could not be read and was left out.")
        return nil
    }

    /// A picture's media ID, loading it on first use.
    func picture(_ path: String) -> String? {
        if media[path] != nil { return path }
        let hasExtension = !(path as NSString).pathExtension.isEmpty
        let candidates = hasExtension ? [path] : ["pdf", "png", "jpg", "jpeg", "svg"].map { path + "." + $0 }
        for candidate in candidates {
            guard let data = loadFile(candidate) else { continue }
            media[path] = ImportedMedia(fileName: (candidate as NSString).lastPathComponent, data: data)
            return path
        }
        note("The picture “\(path)” could not be read and was left out.")
        return nil
    }

    /// The definitions of the macros a formula uses, for the formula's
    /// converter.
    func mathDefinitions(for latex: String) -> String {
        var used: [String] = []
        for name in macroOrder where Self.uses(latex, name) { used.append(name) }
        // Macros used by those macros.
        var index = 0
        while index < used.count {
            let body = macros[used[index]]?.body ?? ""
            for name in macroOrder where !used.contains(name) && Self.uses(body, name) { used.append(name) }
            index += 1
        }
        return macroOrder.filter(used.contains).compactMap { macros[$0]?.definition }.joined()
    }

    private static func uses(_ text: String, _ name: String) -> Bool {
        var rest = text[...]
        while let range = rest.range(of: "\\" + name) {
            let next = rest[range.upperBound...].first
            if next.map({ !$0.isLetter }) ?? true || !(name.last?.isLetter ?? false) { return true }
            rest = rest[range.upperBound...]
        }
        return false
    }
}

// MARK: - Parser

private struct Parser {
    enum Stop: Equatable {
        /// The end of the text.
        case end
        /// `\end{name}`, which is consumed.
        case environment(String)
        /// The next `\item` or the end of the list environment.
        case item(String)
    }

    var characters: [Character]
    var position = 0
    let context: Context
    var style: ImportedTextStyle = []
    var alignment: ImportedAlignment = .start

    init(text: String, context: Context) {
        self.characters = Array(text)
        self.context = context
    }

    var atEnd: Bool { position >= characters.count }
    var current: Character? { position < characters.count ? characters[position] : nil }

    func peek(_ offset: Int = 0) -> Character? {
        let index = position + offset
        return index < characters.count ? characters[index] : nil
    }

    func lookingAt(_ text: String) -> Bool {
        var index = position
        for character in text {
            guard index < characters.count, characters[index] == character else { return false }
            index += 1
        }
        return true
    }

    /// A sub-parser for an argument, sharing the context and current style.
    func parser(for text: String) -> Parser {
        var parser = Parser(text: text, context: context)
        parser.style = style
        return parser
    }

    // MARK: Low-level reading

    mutating func skipSpaces(newlines: Bool = true) {
        while let character = current, character == " " || character == "\t" || (newlines && character == "\n") {
            position += 1
        }
    }

    /// Skips spaces and at most one line break, as TeX does after a
    /// command name; an empty line stays.
    mutating func skipSpacesAfterCommand() {
        while let character = current, character == " " || character == "\t" { position += 1 }
        if current == "\n", peek(1) != "\n" {
            position += 1
            while let character = current, character == " " || character == "\t" { position += 1 }
        }
    }

    /// A command name after the backslash: letters, or one other character.
    mutating func commandName() -> String {
        guard let first = current else { return "" }
        if first.isLetter || first == "@" {
            var name = ""
            while let character = current, character.isLetter || character == "@" {
                name.append(character)
                position += 1
            }
            return name
        }
        position += 1
        return String(first)
    }

    /// A balanced `{…}` group without its braces, or the next token.
    mutating func argument() -> String? {
        skipSpaces()
        guard let character = current else { return nil }
        if character == "{" { return group(open: "{", close: "}") }
        if character == "}" { return nil }
        if character == "\\" {
            position += 1
            return "\\" + commandName()
        }
        position += 1
        return String(character)
    }

    /// An optional `[…]` argument.
    mutating func optionalArgument() -> String? {
        let start = position
        skipSpaces()
        guard current == "[" else {
            position = start
            return nil
        }
        return group(open: "[", close: "]")
    }

    /// The text up to the matching `close`, with nested braces balanced.
    mutating func group(open: Character, close: Character) -> String {
        position += 1
        var depth = 0
        var result = ""
        while let character = current {
            position += 1
            if character == "\\", let next = current {
                result.append(character)
                result.append(next)
                position += 1
                continue
            }
            if character == "{" {
                depth += 1
            } else if character == "}" {
                if close == "}" && depth == 0 { return result }
                depth -= 1
            } else if character == close && depth == 0 {
                return result
            }
            result.append(character)
        }
        return result
    }

    mutating func skipStar() -> Bool {
        if current == "*" {
            position += 1
            return true
        }
        return false
    }

    /// The raw text up to `\end{name}`, which is consumed; nested
    /// environments of the same name are balanced.
    mutating func rawEnvironment(_ name: String) -> String {
        let begin = Array("\\begin{\(name)}")
        let end = Array("\\end{\(name)}")
        var depth = 0
        let start = position
        while position < characters.count {
            if matches(begin) {
                depth += 1
                position += begin.count
            } else if matches(end) {
                if depth == 0 {
                    let text = String(characters[start..<position])
                    position += end.count
                    return text
                }
                depth -= 1
                position += end.count
            } else {
                position += 1
            }
        }
        return String(characters[start..<position])
    }

    private func matches(_ text: [Character]) -> Bool {
        guard position + text.count <= characters.count else { return false }
        for (offset, character) in text.enumerated() where characters[position + offset] != character { return false }
        return true
    }

    /// Replaces the text from `start` to the current position with `text`,
    /// and continues reading it.
    mutating func splice(_ text: String, from start: Int) {
        characters.replaceSubrange(start..<position, with: Array(text))
        position = start
    }

    // MARK: Preamble

    /// Reads macro and theorem definitions, title and authors.
    mutating func scanDefinitions() {
        while let character = current {
            guard character == "\\" else {
                position += 1
                continue
            }
            position += 1
            let name = commandName()
            switch name {
            case "newcommand", "renewcommand", "providecommand", "DeclareRobustCommand", "def", "gdef", "edef",
                "DeclareMathOperator", "newtheorem":
                define(name)
            case "title":
                _ = optionalArgument()
                if let text = argument() {
                    var parser = self.parser(for: text)
                    context.title = parser.inlineContent()
                }
            case "author":
                _ = optionalArgument()
                if let text = argument() { context.authors = authors(text) }
            default:
                break
            }
        }
    }

    /// The names in an `\author` argument, separated by `\and`.
    func authors(_ text: String) -> [String] {
        text.components(separatedBy: "\\and").map { part in
            var parser = self.parser(for: part)
            return LaTeXReader.plainText(parser.inlineContent(stopAtThanks: true))
        }.filter { !$0.isEmpty }
    }

    /// Reads a definition command after its name.
    mutating func define(_ command: String) {
        switch command {
        case "newtheorem":
            _ = skipStar()
            guard let environment = argument() else { return }
            _ = optionalArgument()
            let title = argument() ?? environment
            _ = optionalArgument()
            var parser = self.parser(for: title)
            context.theorems[environment] = LaTeXReader.plainText(parser.inlineContent())
        case "DeclareMathOperator":
            let star = skipStar()
            guard let name = argument().map(macroName), let text = argument() else { return }
            let body = "\\operatorname\(star ? "*" : ""){\(text)}"
            store(name, Context.Macro(parameters: 0, body: body, definition: "\\def\\\(name){\(body)}"))
        case "def", "gdef", "edef":
            skipSpaces()
            guard current == "\\" else { return }
            position += 1
            let name = commandName()
            var parameters = 0
            while current == "#", let digit = peek(1)?.wholeNumberValue {
                parameters = max(parameters, digit)
                position += 2
            }
            guard let body = argument() else { return }
            let pattern = (0..<parameters).map { "#\($0 + 1)" }.joined()
            store(
                name,
                Context.Macro(parameters: parameters, body: body, definition: "\\def\\\(name)\(pattern){\(body)}"))
        default:
            _ = skipStar()
            guard let name = argument().map(macroName) else { return }
            let count = optionalArgument().flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 0
            let defaultArgument = optionalArgument()
            guard let body = argument() else { return }
            let options = (count > 0 ? "[\(count)]" : "") + (defaultArgument.map { "[\($0)]" } ?? "")
            // \def, as KaTeX's \newcommand refuses names it defines itself
            // (such as \R); a default argument needs \newcommand.
            let pattern = (0..<count).map { "#\($0 + 1)" }.joined()
            let definition =
                defaultArgument == nil
                ? "\\def\\\(name)\(pattern){\(body)}" : "\\newcommand{\\\(name)}\(options){\(body)}"
            if command == "providecommand", context.macros[name] != nil { return }
            store(
                name,
                Context.Macro(
                    parameters: count, defaultArgument: defaultArgument, body: body, definition: definition))
        }
    }

    private func macroName(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespaces).drop(while: { $0 == "\\" }))
    }

    private func store(_ name: String, _ macro: Context.Macro) {
        guard !name.isEmpty else { return }
        if context.macros[name] == nil { context.macroOrder.append(name) }
        context.macros[name] = macro
    }

    /// Expands a user macro whose name was just read, if it is one.
    mutating func expandMacro(_ name: String, from start: Int) -> Bool {
        guard let macro = context.macros[name] else { return false }
        context.expansions += 1
        guard context.expansions <= 20_000 else {
            if context.expansions == 20_001 { context.note("Macros expanded too often; the rest stays as text.") }
            return false
        }
        var arguments: [String] = []
        for index in 0..<macro.parameters {
            if index == 0, let defaultArgument = macro.defaultArgument {
                arguments.append(optionalArgument() ?? defaultArgument)
            } else {
                arguments.append(argument() ?? "")
            }
        }
        var body = macro.body
        for (index, value) in arguments.enumerated().reversed() {
            body = body.replacingOccurrences(of: "#\(index + 1)", with: value)
        }
        splice(body, from: start)
        return true
    }

    // MARK: Blocks

    /// Block content up to `stop`.
    mutating func blocks(until stop: Stop) -> [ImportedBlock] {
        var builder = BlockBuilder()
        while let character = current {
            if case .item = stop, lookingAt("\\item"), !(peek(5)?.isLetter ?? false) { break }
            switch character {
            case "\n":
                position += 1
                if current == "\n" {
                    builder.endParagraph(alignment: alignment)
                    skipSpaces()
                } else {
                    builder.space(style)
                }
            case " ", "\t":
                position += 1
                builder.space(style)
            case "\\":
                if handleCommand(&builder, stop: stop) { return builder.finish(alignment: alignment) }
            case "$":
                inlineOrDisplayMath(&builder)
            case "{":
                let saved = style
                let text = group(open: "{", close: "}")
                var parser = self.parser(for: text)
                parser.alignment = alignment
                let content = parser.blocks(until: .end)
                builder.append(content, alignment: alignment)
                style = saved
            case "}":
                position += 1
            case "~":
                position += 1
                builder.text("\u{00A0}", style)
            case "&":
                position += 1
                builder.text(" ", style)
            case "^", "_":
                // Outside math they would be errors in LaTeX.
                position += 1
                builder.text(String(character), style)
            default:
                builder.text(ligature(), style)
            }
        }
        return builder.finish(alignment: alignment)
    }

    /// Paragraph content as inline content, paragraphs joined by spaces.
    mutating func inlineContent(stopAtThanks: Bool = false) -> [ImportedInline] {
        if stopAtThanks, let range = String(characters).range(of: "\\thanks") {
            characters = Array(String(characters)[..<range.lowerBound])
        }
        var result: [ImportedInline] = []
        for block in blocks(until: .end) {
            let inlines: [ImportedInline]
            switch block {
            case .paragraph(let content, _), .title(let content), .heading(_, let content): inlines = content
            case .math(let latex): inlines = [.math(latex: latex)]
            default: continue
            }
            if !result.isEmpty { result.append(.text(" ", [])) }
            result += inlines
        }
        return result
    }

    /// Text characters with TeX's ligatures and German shorthands.
    mutating func ligature() -> String {
        let character = characters[position]
        position += 1
        switch character {
        case "-":
            if current == "-" {
                position += 1
                if current == "-" {
                    position += 1
                    return "—"
                }
                return "–"
            }
            return "-"
        case "`":
            if current == "`" {
                position += 1
                return "“"
            }
            return "‘"
        case "'":
            if current == "'" {
                position += 1
                return "”"
            }
            return "’"
        case "!", "?":
            if current == "`" {
                position += 1
                return character == "!" ? "¡" : "¿"
            }
            return String(character)
        case "\"" where context.german:
            guard let next = current else { return "\"" }
            let shorthands: [Character: String] = [
                "a": "ä", "o": "ö", "u": "ü", "A": "Ä", "O": "Ö", "U": "Ü", "s": "ß", "`": "„", "'": "“",
                "-": "", "=": "-", "~": "-", "|": "", "\"": "", "<": "«", ">": "»",
            ]
            if let replacement = shorthands[next] {
                position += 1
                return replacement
            }
            return "\""
        default:
            return String(character)
        }
    }

    // MARK: Commands

    /// Handles a command at the current backslash. Returns `true` when it
    /// ends the content (`\end` of the environment being read).
    mutating func handleCommand(_ builder: inout BlockBuilder, stop: Stop) -> Bool {
        let start = position
        position += 1
        let name = commandName()
        let isWord = name.first?.isLetter ?? false

        if let symbol = Self.symbols[name] {
            if isWord { skipSpacesAfterCommand() }
            builder.text(symbol, style)
            return false
        }
        if let accent = Self.accents[name] {
            accentedLetter(accent, &builder)
            return false
        }
        if let flag = Self.styleSwitches[name] {
            skipSpacesAfterCommand()
            if name == "em" {
                style.formSymmetricDifference(.italic)
            } else {
                style.insert(flag)
            }
            return false
        }
        if let flag = Self.styleCommands[name] {
            if let text = argument() {
                var parser = self.parser(for: text)
                if name == "emph" {
                    parser.style.formSymmetricDifference(.italic)
                } else {
                    parser.style.insert(flag)
                }
                builder.inlines(parser.inlineContent())
            }
            return false
        }
        if Self.ignoredWithArguments[name] != nil {
            let (optional, required) = Self.ignoredWithArguments[name] ?? (0, 0)
            _ = skipStar()
            for _ in 0..<optional { _ = optionalArgument() }
            for _ in 0..<required { _ = argument() }
            skipSpacesAfterCommand()
            return false
        }

        switch name {
        case "begin":
            guard let environment = argument() else { return false }
            beginEnvironment(environment.trimmingCharacters(in: .whitespaces), &builder)
        case "end":
            let environment = argument()?.trimmingCharacters(in: .whitespaces) ?? ""
            if case .environment(let expected) = stop, expected == environment { return true }
            if case .item(let list) = stop, list == environment {
                position = start
                return true
            }
        case "item":
            // An \item outside a list.
            _ = optionalArgument()
            builder.endParagraph(alignment: alignment)
        case "part", "chapter", "section", "subsection", "subsubsection", "paragraph", "subparagraph":
            heading(name, &builder)
        case "maketitle":
            if let title = context.title { builder.block(.title(title)) }
            if !context.authors.isEmpty {
                builder.block(.paragraph([.text(context.authors.joined(separator: ", "), [])], alignment: .center))
            }
        case "label":
            if let label = argument() { builder.bookmark(label.trimmingCharacters(in: .whitespaces)) }
        case "ref", "eqref", "autoref", "cref", "Cref", "pageref", "nameref", "vref":
            _ = skipStar()
            if let label = argument()?.trimmingCharacters(in: .whitespaces) {
                for (index, part) in label.split(separator: ",").enumerated() {
                    let target = part.trimmingCharacters(in: .whitespaces)
                    if index > 0 { builder.text(", ", style) }
                    builder.inline(.link(.bookmark(target), [.text(target, style)]))
                }
                context.note("References became links named after their labels; LaTeX's numbers aren't carried over.")
            }
        case "cite", "citep", "citet", "parencite", "textcite", "autocite", "footcite", "citeauthor", "citeyear",
            "nocite":
            _ = skipStar()
            _ = optionalArgument()
            _ = optionalArgument()
            if let keys = argument(), name != "nocite" {
                let list = keys.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                builder.text("[" + list.joined(separator: ", ") + "]", style)
            }
            context.note("Citations were kept as their keys in brackets; the bibliography was not imported.")
        case "bibliography", "printbibliography", "addbibresource", "bibliographystyle":
            _ = optionalArgument()
            if name != "printbibliography" { _ = argument() }
            context.note("Citations were kept as their keys in brackets; the bibliography was not imported.")
        case "footnote", "footnotetext":
            _ = optionalArgument()
            if let text = argument() {
                var parser = self.parser(for: text)
                parser.style = []
                builder.inline(.footnote(parser.blocks(until: .end)))
            }
        case "url", "nolinkurl":
            if let url = argument() {
                builder.inline(
                    name == "url" ? .link(.url(url), [.text(url, style.union(.monospace))]) : .text(url, style))
            }
        case "href":
            if let url = argument(), let text = argument() {
                var parser = self.parser(for: text)
                builder.inline(.link(.url(url), parser.inlineContent()))
            }
        case "includegraphics":
            _ = skipStar()
            let options = optionalArgument()
            if let path = argument()?.trimmingCharacters(in: .whitespaces), let id = context.picture(path) {
                builder.inline(.image(ImportedImage(mediaID: id, width: Self.width(options))))
            }
        case "caption":
            _ = optionalArgument()
            if let text = argument() {
                var parser = self.parser(for: text)
                builder.endParagraph(alignment: alignment)
                builder.block(.paragraph(parser.inlineContent(), alignment: alignment == .start ? .center : alignment))
            }
        case "\\", "newline", "linebreak", "cr":
            _ = skipStar()
            _ = optionalArgument()
            builder.inline(.lineBreak)
        case "par":
            builder.endParagraph(alignment: alignment)
        case "newpage", "clearpage", "cleardoublepage", "pagebreak":
            _ = optionalArgument()
            builder.endParagraph(alignment: alignment)
            builder.block(.pageBreak)
        case "centering":
            alignment = .center
        case "raggedleft":
            alignment = .end
        case "raggedright":
            alignment = .start
        case "verb", "lstinline":
            _ = skipStar()
            if name == "lstinline" { _ = optionalArgument() }
            if current == "{", let text = argument() {
                builder.text(text, style.union(.monospace))
                return false
            }
            guard let delimiter = current else { return false }
            position += 1
            var text = ""
            while let character = current, character != delimiter, character != "\n" {
                text.append(character)
                position += 1
            }
            position += 1
            builder.text(text, style.union(.monospace))
        case "(":
            builder.inline(.math(latex: mathText(until: "\\)")))
        case "[":
            builder.endParagraph(alignment: alignment)
            displayMath(mathText(until: "\\]"), &builder)
        case "input", "include", "subfile", "import", "subimport":
            let directory = name.hasSuffix("import") ? (argument() ?? "") : ""
            guard let path = argument()?.trimmingCharacters(in: .whitespaces) else { return false }
            if let text = context.inputText(directory + path) {
                splice(context.body(of: text) + (name == "include" ? "\n\n\\clearpage\n\n" : ""), from: start)
            }
        case "newcommand", "renewcommand", "providecommand", "DeclareRobustCommand", "def", "gdef", "edef",
            "DeclareMathOperator", "newtheorem":
            define(name)
        case "title", "author", "date", "thanks":
            _ = optionalArgument()
            _ = argument()
        case "tableofcontents", "listoffigures", "listoftables":
            context.note("The table of contents and lists of figures or tables were left out.")
        case "enquote":
            _ = skipStar()
            if let text = argument() {
                var parser = self.parser(for: text)
                builder.text(context.german ? "„" : "“", style)
                builder.inlines(parser.inlineContent())
                builder.text(context.german ? "“" : "”", style)
            }
        case "multicolumn":
            // Outside a table: keep the content.
            _ = argument()
            _ = argument()
            if let text = argument() {
                var parser = self.parser(for: text)
                builder.inlines(parser.inlineContent())
            }
        case "multirow":
            _ = argument()
            _ = optionalArgument()
            _ = argument()
            if let text = argument() {
                var parser = self.parser(for: text)
                builder.inlines(parser.inlineContent())
            }
        case "normalfont", "textnormal", "rmfamily", "upshape", "mdseries", "textup", "textmd", "textrm":
            if ["textnormal", "textup", "textmd", "textrm"].contains(name) {
                if let text = argument() {
                    var parser = self.parser(for: text)
                    parser.style = name == "textnormal" ? [] : style
                    builder.inlines(parser.inlineContent())
                }
            } else {
                skipSpacesAfterCommand()
                style = []
            }
        default:
            if expandMacro(name, from: start) { return false }
            if isWord {
                context.unknown(command: name)
                skipSpacesAfterCommand()
            } else if !name.isEmpty {
                // \, \; \! \  and other spacing or unknown symbols.
                builder.text(Self.spacing[name] ?? "", style)
            }
        }
        return false
    }

    /// An accent command and its letter, as one precomposed character.
    mutating func accentedLetter(_ accent: Character, _ builder: inout BlockBuilder) {
        guard var base = argument() else { return }
        if base == "\\i" || base == "ı" { base = "i" }
        if base == "\\j" || base == "ȷ" { base = "j" }
        builder.text((base + String(accent)).precomposedStringWithCanonicalMapping, style)
    }

    mutating func heading(_ command: String, _ builder: inout BlockBuilder) {
        let starred = skipStar()
        _ = optionalArgument()
        guard let text = argument() else { return }
        let levels: [String: Int] =
            context.hasChapters
            ? [
                "part": 1, "chapter": 1, "section": 2, "subsection": 3, "subsubsection": 4, "paragraph": 5,
                "subparagraph": 6,
            ]
            : ["part": 1, "section": 1, "subsection": 2, "subsubsection": 3, "paragraph": 4, "subparagraph": 5]
        var parser = self.parser(for: text)
        let content = parser.inlineContent()
        _ = starred
        builder.endParagraph(alignment: alignment)
        builder.block(.heading(level: levels[command] ?? 1, content))
    }

    // MARK: Environments

    mutating func beginEnvironment(_ name: String, _ builder: inout BlockBuilder) {
        builder.endParagraph(alignment: alignment)
        let base = name.hasSuffix("*") ? String(name.dropLast()) : name
        switch base {
        case "itemize", "enumerate", "description", "compactitem", "compactenum", "inparaenum", "asparaenum",
            "asparaitem", "dinglist":
            _ = optionalArgument()
            builder.block(list(name, ordered: base.contains("enum")))
        case "equation", "align", "gather", "multline", "flalign", "alignat", "eqnarray", "displaymath", "math":
            if base == "alignat" { _ = argument() }
            let body = rawEnvironment(name)
            let wrapped: String
            switch base {
            case "align", "flalign", "alignat", "eqnarray": wrapped = "\\begin{aligned}\(body)\\end{aligned}"
            case "gather": wrapped = "\\begin{gathered}\(body)\\end{gathered}"
            default: wrapped = body
            }
            if base == "math" {
                builder.inline(.math(latex: math(body, &builder)))
            } else {
                displayMath(wrapped, &builder)
            }
        case "verbatim", "Verbatim", "lstlisting", "minted", "alltt":
            if base == "minted" { _ = optionalArgument() }
            if base == "minted" { _ = argument() } else { _ = optionalArgument() }
            var code = rawEnvironment(name)
            if code.hasPrefix("\n") { code.removeFirst() }
            if code.hasSuffix("\n") { code.removeLast() }
            builder.block(.code(code))
        case "comment":
            _ = rawEnvironment(name)
        case "quote", "quotation", "verse":
            var parser = self.parser(for: rawEnvironment(name))
            builder.block(.quote(parser.blocks(until: .end)))
        case "center", "flushright", "flushleft":
            var parser = self.parser(for: rawEnvironment(name))
            parser.alignment = base == "center" ? .center : base == "flushright" ? .end : .start
            builder.append(parser.blocks(until: .end), alignment: parser.alignment)
        case "tabular", "tabularx", "tabulary", "longtable", "tabu", "array", "supertabular", "xtabular":
            if base == "tabularx" || base == "tabulary" || name == "tabular*" { _ = argument() }
            _ = optionalArgument()
            let specification = argument() ?? ""
            let body = rawEnvironment(name)
            if let table = table(body, specification: specification) { builder.block(.table(table)) }
        case "figure", "table", "wrapfigure", "subfigure", "minipage", "adjustbox", "landscape", "frame",
            "multicols", "small", "footnotesize", "scriptsize", "large", "Large", "sloppypar", "samepage",
            "document", "titlepage", "spacing", "onehalfspace", "doublespace", "singlespace":
            _ = optionalArgument()
            if ["wrapfigure", "subfigure", "minipage", "multicols", "spacing", "adjustbox"].contains(base) {
                _ = argument()
            }
            if base == "wrapfigure" { _ = optionalArgument() }
            var parser = self.parser(for: rawEnvironment(name))
            parser.alignment = alignment
            builder.append(parser.blocks(until: .end), alignment: alignment)
        case "abstract":
            var parser = self.parser(for: rawEnvironment(name))
            let title = context.german ? "Zusammenfassung" : "Abstract"
            builder.block(.paragraph([.text(title, .bold)], alignment: .center))
            builder.append(parser.blocks(until: .end), alignment: .start)
        case "proof":
            let title =
                optionalArgument().map { text -> String in
                    var parser = self.parser(for: text)
                    return LaTeXReader.plainText(parser.inlineContent())
                } ?? (context.german ? "Beweis" : "Proof")
            theorem(title, style: .italic, body: rawEnvironment(name), &builder)
        case "thebibliography":
            _ = argument()
            _ = rawEnvironment(name)
            context.note("The bibliography was not imported.")
        default:
            if let title = context.theorems[base] ?? Self.theoremTitles[base] {
                let extra =
                    optionalArgument().map { text -> String in
                        var parser = self.parser(for: text)
                        return " (" + LaTeXReader.plainText(parser.inlineContent()) + ")"
                    } ?? ""
                theorem(title + extra, style: .bold, body: rawEnvironment(name), &builder)
            } else {
                context.unknown(environment: name)
                var parser = self.parser(for: rawEnvironment(name))
                builder.append(parser.blocks(until: .end), alignment: alignment)
            }
        }
    }

    /// A theorem-like environment: its title before the first paragraph.
    mutating func theorem(
        _ title: String, style titleStyle: ImportedTextStyle, body: String,
        _ builder: inout BlockBuilder
    ) {
        var parser = self.parser(for: body)
        var blocks = parser.blocks(until: .end)
        let lead: [ImportedInline] = [.text(title + ".", titleStyle), .text(" ", [])]
        if case .paragraph(let content, let alignment)? = blocks.first {
            blocks[0] = .paragraph(lead + content, alignment: alignment)
        } else {
            blocks.insert(.paragraph(lead, alignment: .start), at: 0)
        }
        builder.append(blocks, alignment: .start)
    }

    mutating func list(_ name: String, ordered: Bool) -> ImportedBlock {
        var items: [[ImportedBlock]] = []
        skipSpaces()
        while !atEnd {
            if lookingAt("\\item") {
                position += 5
                let label = optionalArgument()
                skipSpaces()
                var content = blocks(until: .item(name))
                if let label {
                    var parser = self.parser(for: label)
                    let term = parser.inlineContent().map { inline -> ImportedInline in
                        if case .text(let value, let style) = inline { return .text(value, style.union(.bold)) }
                        return inline
                    }
                    if case .paragraph(let inlines, let alignment)? = content.first {
                        content[0] = .paragraph(term + [.text(" ", [])] + inlines, alignment: alignment)
                    } else {
                        content.insert(.paragraph(term), at: 0)
                    }
                }
                items.append(content)
            } else if lookingAt("\\end") {
                position += 4
                _ = argument()
                break
            } else {
                // Text before the first \item.
                _ = blocks(until: .item(name))
                if !lookingAt("\\item") && !lookingAt("\\end") { break }
            }
        }
        return .list(ordered: ordered, items: items)
    }

    // MARK: Math

    mutating func inlineOrDisplayMath(_ builder: inout BlockBuilder) {
        position += 1
        if current == "$" {
            position += 1
            builder.endParagraph(alignment: alignment)
            displayMath(mathText(until: "$$"), &builder)
        } else {
            let latex = mathText(until: "$")
            builder.inline(.math(latex: math(latex, &builder)))
        }
    }

    /// The raw formula up to `terminator`, which is consumed.
    mutating func mathText(until terminator: String) -> String {
        var result = ""
        var depth = 0
        while let character = current {
            if depth == 0 && lookingAt(terminator) {
                position += terminator.count
                return result
            }
            if character == "\\", let next = peek(1) {
                result.append(character)
                result.append(next)
                position += 2
                continue
            }
            if character == "{" { depth += 1 }
            if character == "}" { depth -= 1 }
            result.append(character)
            position += 1
        }
        return result
    }

    mutating func displayMath(_ latex: String, _ builder: inout BlockBuilder) {
        builder.endParagraph(alignment: alignment)
        let formula = math(latex, &builder)
        if !formula.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { builder.block(.math(latex: formula)) }
        builder.flushPendingBookmarks()
    }

    /// A formula without labels (which become bookmarks after it) and
    /// numbering commands, with the definitions of the macros it uses.
    mutating func math(_ latex: String, _ builder: inout BlockBuilder) -> String {
        var text = latex
        while let range = text.range(of: "\\label{") {
            guard let end = text[range.upperBound...].firstIndex(of: "}") else { break }
            builder.pendingBookmark(String(text[range.upperBound..<end]).trimmingCharacters(in: .whitespaces))
            text.removeSubrange(range.lowerBound...end)
        }
        for command in ["\\nonumber", "\\notag"] { text = text.replacingOccurrences(of: command, with: "") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return context.mathDefinitions(for: trimmed) + trimmed
    }

    // MARK: Tables

    mutating func table(_ body: String, specification: String) -> ImportedTable? {
        let columnCount = max(1, Self.columnCount(specification))
        var rows: [[ImportedCell]] = []
        // Grid rows still covered by a \multirow above, by column.
        var covered: [Int: Int] = [:]
        var headerRows = 0
        for rawRow in Self.split(body, separator: "\\\\") {
            var row = rawRow
            _ = Self.stripRules(&row)
            if row.contains("\\endhead") || row.contains("\\endfirsthead") {
                headerRows = rows.count
                row = row.replacingOccurrences(of: "\\endfirsthead", with: "")
                    .replacingOccurrences(of: "\\endhead", with: "")
            }
            let cells = Self.split(row, separator: "&")
            if cells.count == 1 && cells[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            var result: [ImportedCell] = []
            var column = 0
            for cellText in cells {
                var text = cellText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let remaining = covered[column], remaining > 0, text.isEmpty {
                    covered[column] = remaining - 1
                    column += 1
                    continue
                }
                var columnSpan = 1
                var rowSpan = 1
                if text.hasPrefix("\\multicolumn") {
                    var parser = self.parser(for: String(text.dropFirst("\\multicolumn".count)))
                    columnSpan = Int(parser.argument()?.trimmingCharacters(in: .whitespaces) ?? "") ?? 1
                    _ = parser.argument()
                    text = parser.argument() ?? ""
                }
                if text.hasPrefix("\\multirow") {
                    var parser = self.parser(for: String(text.dropFirst("\\multirow".count)))
                    _ = parser.optionalArgument()
                    rowSpan = abs(Int(parser.argument()?.trimmingCharacters(in: .whitespaces) ?? "") ?? 1)
                    _ = parser.optionalArgument()
                    _ = parser.argument()
                    _ = parser.optionalArgument()
                    text = parser.argument() ?? ""
                }
                columnSpan = max(1, min(columnSpan, columnCount - column))
                if rowSpan > 1 { for offset in 0..<columnSpan { covered[column + offset] = rowSpan - 1 } }
                var parser = self.parser(for: text)
                parser.style = []
                result.append(
                    ImportedCell(blocks: parser.blocks(until: .end), columnSpan: columnSpan, rowSpan: rowSpan))
                column += columnSpan
            }
            rows.append(result)
        }
        if headerRows == 0, let first = body.range(of: "\\midrule") ?? body.range(of: "\\hline\\hline") {
            // The rows above the first \midrule are the header (booktabs).
            let above = Self.split(String(body[..<first.lowerBound]), separator: "\\\\").filter { row in
                var row = row
                _ = Self.stripRules(&row)
                return !row.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !above.isEmpty && above.count < rows.count { headerRows = above.count }
        }
        // Spans can't reach past the table.
        for (index, row) in rows.enumerated() {
            for (cellIndex, cell) in row.enumerated() where cell.rowSpan > rows.count - index {
                rows[index][cellIndex].rowSpan = rows.count - index
            }
        }
        guard !rows.isEmpty else { return nil }
        return ImportedTable(rows: rows, headerRows: headerRows, columnCount: columnCount)
    }

    /// Removes rules (`\hline`, booktabs, `\cline`) from a row; returns
    /// whether there were any.
    static func stripRules(_ row: inout String) -> Bool {
        var found = false
        for rule in ["\\hline", "\\toprule", "\\midrule", "\\bottomrule", "\\specialrule", "\\cmidrule", "\\cline"] {
            while let range = row.range(of: rule) {
                found = true
                var end = range.upperBound
                // \cline{2-3}, \cmidrule(lr){1-2}, \specialrule{a}{b}{c}
                var tail = row[end...]
                while let first = tail.first, first == "(" || first == "{" {
                    let close: Character = first == "(" ? ")" : "}"
                    guard let closing = tail.firstIndex(of: close) else { break }
                    end = row.index(after: closing)
                    tail = row[end...]
                }
                row.removeSubrange(range.lowerBound..<end)
            }
        }
        return found
    }

    /// The number of columns in a `tabular` specification.
    static func columnCount(_ specification: String) -> Int {
        var count = 0
        var characters = Array(specification)[...]
        while let character = characters.popFirst() {
            switch character {
            case "l", "c", "r", "X", "L", "C", "R", "J", "S":
                count += 1
            case "p", "m", "b", "w", "W":
                count += 1
                skipGroups(&characters, count: character == "w" || character == "W" ? 2 : 1)
            case "@", "!", ">", "<":
                skipGroups(&characters, count: 1)
            case "*":
                let times = Int(firstGroup(&characters)) ?? 1
                count += times * columnCount(firstGroup(&characters))
            default:
                break
            }
        }
        return count
    }

    private static func firstGroup(_ characters: inout ArraySlice<Character>) -> String {
        while characters.first == " " { characters.removeFirst() }
        guard characters.first == "{" else { return characters.popFirst().map(String.init) ?? "" }
        characters.removeFirst()
        var depth = 0
        var result = ""
        while let character = characters.popFirst() {
            if character == "{" { depth += 1 }
            if character == "}" {
                if depth == 0 { break }
                depth -= 1
            }
            result.append(character)
        }
        return result
    }

    private static func skipGroups(_ characters: inout ArraySlice<Character>, count: Int) {
        for _ in 0..<count { _ = firstGroup(&characters) }
    }

    /// Splits at `separator` outside braces and escapes.
    static func split(_ text: String, separator: String) -> [String] {
        let characters = Array(text)
        let pattern = Array(separator)
        var parts: [String] = []
        var current = ""
        var depth = 0
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if depth == 0, index + pattern.count <= characters.count,
                Array(characters[index..<index + pattern.count]) == pattern
            {
                parts.append(current)
                current = ""
                index += pattern.count
                // \\[2pt] after a row.
                if separator == "\\\\", index < characters.count, characters[index] == "[" {
                    while index < characters.count, characters[index] != "]" { index += 1 }
                    index += 1
                }
                continue
            }
            if character == "\\", index + 1 < characters.count {
                current.append(character)
                current.append(characters[index + 1])
                index += 2
                continue
            }
            if character == "{" { depth += 1 }
            if character == "}" { depth -= 1 }
            current.append(character)
            index += 1
        }
        parts.append(current)
        return parts
    }

    // MARK: Pictures

    /// The width of `\includegraphics` options in points, if given; text
    /// width fractions use LaTeX's default text width.
    static func width(_ options: String?) -> Double? {
        guard let options else { return nil }
        for option in options.split(separator: ",") {
            let parts = option.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == "width" || parts[0] == "scale" else { continue }
            if parts[0] == "scale" { return nil }
            return length(parts[1])
        }
        return nil
    }

    static func length(_ text: String) -> Double? {
        let relative: [String: Double] = [
            "\\textwidth": 345, "\\linewidth": 345, "\\columnwidth": 345, "\\hsize": 345, "\\paperwidth": 597,
        ]
        for (name, points) in relative where text.hasSuffix(name) {
            let factor = text.dropLast(name.count).trimmingCharacters(in: .whitespaces)
            return (factor.isEmpty ? 1 : Double(factor) ?? 1) * points
        }
        let units: [String: Double] = [
            "pt": 1, "bp": 1, "mm": 72 / 25.4, "cm": 72 / 2.54, "in": 72, "em": 10, "ex": 4.3, "pc": 12,
        ]
        for (unit, points) in units where text.hasSuffix(unit) {
            if let value = Double(text.dropLast(unit.count).trimmingCharacters(in: .whitespaces)) {
                return value * points
            }
        }
        return nil
    }

    // MARK: Tables of names

    static let symbols: [String: String] = [
        "&": "&", "%": "%", "$": "$", "#": "#", "_": "_", "{": "{", "}": "}", "textbackslash": "\\",
        "ldots": "…", "dots": "…", "textellipsis": "…", "textendash": "–", "textemdash": "—",
        "textquoteleft": "‘", "textquoteright": "’", "textquotedblleft": "“", "textquotedblright": "”",
        "glqq": "„", "grqq": "“", "glq": "‚", "grq": "‘", "flqq": "«", "frqq": "»", "flq": "‹", "frq": "›",
        "guillemotleft": "«", "guillemotright": "»", "S": "§", "P": "¶", "copyright": "©", "textcopyright": "©",
        "textregistered": "®", "texttrademark": "™", "euro": "€", "EUR": "€", "texteuro": "€", "pounds": "£",
        "textsterling": "£", "textdegree": "°", "degree": "°", "textbullet": "•", "dag": "†", "ddag": "‡",
        "ss": "ß", "SS": "SS", "ae": "æ", "AE": "Æ", "oe": "œ", "OE": "Œ", "o": "ø", "O": "Ø", "aa": "å",
        "AA": "Å", "l": "ł", "L": "Ł", "i": "ı", "j": "ȷ", "LaTeX": "LaTeX", "TeX": "TeX", "LaTeXe": "LaTeX2ε",
        "BibTeX": "BibTeX", "textasciitilde": "~", "textasciicircum": "^", "textless": "<", "textgreater": ">",
        "textbar": "|", "textunderscore": "_", "slash": "/", "textperiodcentered": "·", "texttimes": "×",
        "checkmark": "✓", "quad": "\u{2003}", "qquad": "\u{2003}\u{2003}", "enspace": "\u{2002}",
        "thinspace": "\u{2009}", "nobreakspace": "\u{00A0}", "space": " ", "hfill": " ", "dotfill": " ",
        "hrulefill": " ", "ie": "i.e.", "eg": "e.g.", "today": "",
    ]

    static let spacing: [String: String] = [
        ",": "\u{2009}", ";": "\u{2005}", ":": "\u{2005}", "!": "", " ": " ", "/": "", "@": "", "-": "\u{00AD}",
        "\n": " ", "\t": " ", "=": "", ">": "", "<": "",
    ]

    static let accents: [String: Character] = [
        "\"": "\u{0308}", "'": "\u{0301}", "`": "\u{0300}", "^": "\u{0302}", "~": "\u{0303}", "=": "\u{0304}",
        ".": "\u{0307}", "u": "\u{0306}", "v": "\u{030C}", "H": "\u{030B}", "c": "\u{0327}", "k": "\u{0328}",
        "r": "\u{030A}", "d": "\u{0323}", "b": "\u{0331}",
    ]

    static let styleSwitches: [String: ImportedTextStyle] = [
        "bfseries": .bold, "bf": .bold, "itshape": .italic, "it": .italic, "slshape": .italic, "sl": .italic,
        "em": .italic, "ttfamily": .monospace, "tt": .monospace, "scshape": .smallCaps, "sc": .smallCaps,
    ]

    static let styleCommands: [String: ImportedTextStyle] = [
        "textbf": .bold, "textit": .italic, "textsl": .italic, "emph": .italic, "texttt": .monospace,
        "textsc": .smallCaps, "underline": .underline, "uline": .underline, "ul": .underline, "sout": .strikethrough,
        "st": .strikethrough, "textsuperscript": .superscript, "textsubscript": .subscript, "mbox": [], "hbox": [],
        "text": [], "textsf": [], "makebox": [], "fbox": [], "framebox": [], "strong": .bold,
        "code": .monospace, "path": .monospace,
    ]

    /// Commands left out with their arguments: (optional, required).
    static let ignoredWithArguments: [String: (Int, Int)] = [
        "documentclass": (1, 1), "usepackage": (1, 1), "RequirePackage": (1, 1), "vspace": (0, 1),
        "hspace": (0, 1), "setlength": (0, 2), "addtolength": (0, 2), "setcounter": (0, 2),
        "addtocounter": (0, 2), "pagestyle": (0, 1), "thispagestyle": (0, 1), "pagenumbering": (0, 1),
        "geometry": (0, 1), "hypersetup": (0, 1), "graphicspath": (0, 1), "small": (0, 0), "footnotesize": (0, 0),
        "scriptsize": (0, 0), "tiny": (0, 0), "large": (0, 0), "Large": (0, 0), "LARGE": (0, 0), "huge": (0, 0),
        "Huge": (0, 0), "normalsize": (0, 0), "noindent": (0, 0), "indent": (0, 0), "smallskip": (0, 0),
        "medskip": (0, 0), "bigskip": (0, 0), "vfill": (0, 0), "sffamily": (0, 0), "selectlanguage": (0, 1),
        "color": (1, 1), "definecolor": (0, 3), "renewenvironment": (1, 3), "newenvironment": (2, 3),
        "lstset": (0, 1), "setminted": (0, 1), "bibliographystyle": (0, 1), "frontmatter": (0, 0),
        "mainmatter": (0, 0), "backmatter": (0, 0), "appendix": (0, 0), "protect": (0, 0), "relax": (0, 0),
        "makeatletter": (0, 0), "makeatother": (0, 0), "nopagebreak": (1, 0), "allowbreak": (0, 0),
        "linespread": (0, 1), "onehalfspacing": (0, 0), "doublespacing": (0, 0), "singlespacing": (0, 0),
        "centerline": (0, 0), "index": (0, 1), "glossary": (0, 1), "phantomsection": (0, 0),
        "addcontentsline": (0, 3), "markboth": (0, 2), "markright": (0, 1), "captionsetup": (1, 1),
        "sisetup": (0, 1), "usetikzlibrary": (0, 1), "tikzset": (0, 1), "pgfplotsset": (0, 1),
        "newcounter": (1, 1), "numberwithin": (0, 2), "theoremstyle": (0, 1), "newlength": (0, 1),
        "rule": (1, 2), "vskip": (0, 0), "hskip": (0, 0), "FloatBarrier": (0, 0), "newgeometry": (0, 1),
        "restoregeometry": (0, 0), "textcolor": (0, 1), "colorbox": (0, 1), "date": (0, 1),
        "selectfont": (0, 0), "fontsize": (0, 2), "usefont": (0, 4), "fontfamily": (0, 1), "hyphenation": (0, 1),
    ]

    static let theoremTitles: [String: String] = [
        "theorem": "Theorem", "lemma": "Lemma", "corollary": "Corollary", "proposition": "Proposition",
        "definition": "Definition", "remark": "Remark", "example": "Example", "conjecture": "Conjecture",
        "note": "Note", "claim": "Claim",
    ]
}

// MARK: - Block builder

/// Collects inline content into paragraphs and paragraphs into blocks.
private struct BlockBuilder {
    var blocks: [ImportedBlock] = []
    var inlines: [ImportedInline] = []
    var bookmarks: [String] = []

    mutating func text(_ value: String, _ style: ImportedTextStyle) {
        guard !value.isEmpty else { return }
        if case .text(let previous, let previousStyle)? = inlines.last, previousStyle == style {
            inlines[inlines.count - 1] = .text(previous + value, style)
        } else {
            inlines.append(.text(value, style))
        }
    }

    mutating func space(_ style: ImportedTextStyle) {
        guard let last = inlines.last else { return }
        if case .text(let value, _) = last, value.hasSuffix(" ") || value.hasSuffix("\u{00A0}") { return }
        if case .lineBreak = last { return }
        text(" ", style)
    }

    mutating func inline(_ inline: ImportedInline) {
        inlines.append(inline)
    }

    mutating func inlines(_ content: [ImportedInline]) {
        for inline in content {
            if case .text(let value, let style) = inline { text(value, style) } else { inlines.append(inline) }
        }
    }

    /// A label: in the paragraph being read, else in the heading just read.
    mutating func bookmark(_ name: String) {
        if inlines.allSatisfy(isBlank), case .heading(let level, let content)? = blocks.last {
            blocks[blocks.count - 1] = .heading(level: level, content + [.bookmark(name)])
        } else {
            inlines.append(.bookmark(name))
        }
    }

    /// A label from a formula, placed after it.
    mutating func pendingBookmark(_ name: String) {
        bookmarks.append(name)
    }

    mutating func flushPendingBookmarks() {
        guard !bookmarks.isEmpty else { return }
        blocks.append(.paragraph(bookmarks.map { .bookmark($0) }))
        bookmarks = []
    }

    mutating func block(_ block: ImportedBlock) {
        blocks.append(block)
    }

    /// Blocks from an environment or group: a single paragraph joins the
    /// text around it.
    mutating func append(_ content: [ImportedBlock], alignment: ImportedAlignment) {
        if content.count == 1, case .paragraph(let content, .start) = content[0] {
            inlines(content)
            return
        }
        guard !content.isEmpty else { return }
        endParagraph(alignment: alignment)
        blocks += content
    }

    mutating func endParagraph(alignment: ImportedAlignment) {
        var content = inlines
        inlines = []
        flushPendingBookmarks()
        // Trim spaces at both ends.
        while case .text(let value, let style)? = content.first {
            let trimmed = String(value.drop(while: { $0 == " " || $0 == "\n" }))
            if trimmed.isEmpty {
                content.removeFirst()
            } else {
                content[0] = .text(trimmed, style)
                break
            }
        }
        while case .text(let value, let style)? = content.last {
            let trimmed = String(value.reversed().drop(while: { $0 == " " || $0 == "\n" }).reversed())
            if trimmed.isEmpty {
                content.removeLast()
            } else {
                content[content.count - 1] = .text(trimmed, style)
                break
            }
        }
        while case .lineBreak? = content.last { content.removeLast() }
        guard !content.isEmpty else { return }
        blocks.append(.paragraph(content, alignment: alignment))
    }

    mutating func finish(alignment: ImportedAlignment) -> [ImportedBlock] {
        endParagraph(alignment: alignment)
        return blocks
    }

    private func isBlank(_ inline: ImportedInline) -> Bool {
        if case .text(let value, _) = inline { return value.allSatisfy(\.isWhitespace) }
        return false
    }
}
