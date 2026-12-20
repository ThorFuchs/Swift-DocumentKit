import Foundation
import Testing

@testable import DocumentImport

private func t(_ value: String, _ style: ImportedTextStyle = []) -> ImportedInline { .text(value, style) }
private func paragraph(_ content: ImportedInline..., alignment: ImportedAlignment = .start) -> ImportedBlock {
    .paragraph(content, alignment: alignment)
}

@Suite("LaTeX import")
struct LaTeXReaderTests {
    @Test func readsTitleSectionsAndText() {
        let document = LaTeXReader.read(
            #"""
            \documentclass{article}
            \usepackage[ngerman]{babel} % German shorthands
            \title{Ein \emph{kleiner} Bericht}
            \author{Ada Lovelace\thanks{Universität} \and Alan Turing}
            \begin{document}
            \maketitle
            \section{Einleitung}\label{sec:intro}
            Text mit \textbf{fett}, \emph{kursiv}, {\bf alt} und \texttt{code}.
            Gr"o"se -- und ``Zitat'' \glqq de\grqq{}~--- 100\,\% \& mehr.% joined
            weiter\\ neue Zeile

            \subsection*{Ende}
            Siehe~\ref{sec:intro}.
            \end{document}
            """#)
        #expect(document.title == "Ein kleiner Bericht")
        #expect(document.authors == ["Ada Lovelace", "Alan Turing"])
        #expect(
            document.blocks == [
                .title([t("Ein "), t("kleiner", .italic), t(" Bericht")]),
                paragraph(t("Ada Lovelace, Alan Turing"), alignment: .center),
                .heading(level: 1, [t("Einleitung"), .bookmark("sec:intro")]),
                paragraph(
                    t("Text mit "), t("fett", .bold), t(", "), t("kursiv", .italic), t(", "), t("alt", .bold),
                    t(" und "), t("code", .monospace),
                    t(". Größe – und “Zitat” „de“\u{00A0}— 100\u{2009}% & mehr.weiter"), .lineBreak,
                    t("neue Zeile")),
                .heading(level: 2, [t("Ende")]),
                paragraph(t("Siehe\u{00A0}"), .link(.bookmark("sec:intro"), [t("sec:intro")]), t(".")),
            ])
        #expect(document.notes.map(\.message).contains { $0.contains("References became links") })
    }

    @Test func readsListsQuotesCodeAndTheorems() {
        let document = LaTeXReader.read(
            #"""
            \newtheorem{satz}{Satz}
            \begin{itemize}
              \item Eins
              \item Zwei
              \begin{enumerate}
                \item Unter
              \end{enumerate}
            \end{itemize}
            \begin{description}\item[Begriff] Erklärung\end{description}
            \begin{quote}Zitat\end{quote}
            \begin{verbatim}
            let x = 1 % kein Kommentar
            \end{verbatim}
            \begin{satz}[Pythagoras] Gilt. \end{satz}
            \begin{proof} Klar. \end{proof}
            \begin{center} Mitte \end{center}
            \newpage
            """#)
        #expect(
            document.blocks == [
                .list(
                    ordered: false,
                    items: [
                        [paragraph(t("Eins"))],
                        [paragraph(t("Zwei")), .list(ordered: true, items: [[paragraph(t("Unter"))]])],
                    ]),
                .list(ordered: false, items: [[paragraph(t("Begriff", .bold), t(" "), t("Erklärung"))]]),
                .quote([paragraph(t("Zitat"))]),
                .code("let x = 1 % kein Kommentar"),
                paragraph(t("Satz (Pythagoras).", .bold), t(" Gilt.")),
                paragraph(t("Proof.", .italic), t(" Klar.")),
                paragraph(t("Mitte"), alignment: .center),
                .pageBreak,
            ])
    }

    @Test func keepsMathAsLaTeXWithMacrosAndLabels() {
        let document = LaTeXReader.read(
            #"""
            \newcommand{\R}{\mathbb{R}}
            \newcommand{\norm}[1]{\lVert #1 \rVert}
            \DeclareMathOperator{\sgn}{sgn}
            Inline $x \in \R$ und \(y\).
            \begin{equation}\label{eq:1}
              E = mc^2 \nonumber
            \end{equation}
            \begin{align*}
            a &= \norm{b} \\ c &= \sgn d
            \end{align*}
            $$z$$
            """#)
        #expect(
            document.blocks == [
                paragraph(
                    t("Inline "), .math(latex: #"\def\R{\mathbb{R}}x \in \R"#), t(" und "),
                    .math(latex: "y"), t(".")),
                .math(latex: "E = mc^2"),
                paragraph(.bookmark("eq:1")),
                .math(
                    latex: #"\def\norm#1{\lVert #1 \rVert}\def\sgn{\operatorname{sgn}}"#
                        + "\\begin{aligned}\na &= \\norm{b} \\\\ c &= \\sgn d\n\\end{aligned}"),
                .math(latex: "z"),
            ])
    }

    @Test func expandsTextMacros() {
        let document = LaTeXReader.read(
            #"""
            \newcommand{\name}[1]{\textbf{#1}}
            \newcommand{\gruss}[1][Hallo]{#1 Welt}
            \def\firma{ACME}
            \name{Thorsten}, \gruss, \gruss[Servus], \firma{} AG.
            """#)
        #expect(
            document.blocks == [
                paragraph(t("Thorsten", .bold), t(", Hallo Welt, Servus Welt, ACME AG."))
            ])
    }

    @Test func readsTablesWithSpans() {
        let document = LaTeXReader.read(
            #"""
            \begin{table}[h]
            \centering
            \begin{tabular}{@{}l*{2}{c}@{}}
            \toprule
            \textbf{A} & B & C \\ \midrule
            \multicolumn{2}{c}{breit} & 3 \\
            \multirow{2}{*}{hoch} & 5 & 6 \\
             & 8 & 9 \\ \bottomrule
            \end{tabular}
            \caption{Tabelle}
            \end{table}
            """#)
        let cell = { (text: String) in ImportedCell(blocks: [paragraph(t(text))]) }
        #expect(
            document.blocks == [
                .table(
                    ImportedTable(
                        rows: [
                            [ImportedCell(blocks: [paragraph(t("A", .bold))]), cell("B"), cell("C")],
                            [ImportedCell(blocks: [paragraph(t("breit"))], columnSpan: 2), cell("3")],
                            [ImportedCell(blocks: [paragraph(t("hoch"))], rowSpan: 2), cell("5"), cell("6")],
                            [cell("8"), cell("9")],
                        ],
                        headerRows: 1,
                        columnCount: 3
                    )),
                paragraph(t("Tabelle"), alignment: .center),
            ])
    }

    @Test func readsLinksFootnotesCitationsAndPictures() {
        let document = LaTeXReader.read(
            #"""
            \href{https://typst.app}{Typst} und \url{https://x.org}.\footnote{Eine \emph{Fußnote}.}
            Laut \cite{knuth,lamport}.
            \begin{figure}\centering\includegraphics[width=5cm]{bild}\caption{Bild}\end{figure}
            \includegraphics{fehlt.png}
            \unbekannt{Text}
            \begin{seltsam}Inhalt\end{seltsam}
            """#
        ) { path in path == "bild.png" ? Data([1, 2, 3]) : nil }
        #expect(
            document.blocks == [
                paragraph(
                    .link(.url("https://typst.app"), [t("Typst")]), t(" und "),
                    .link(.url("https://x.org"), [t("https://x.org", .monospace)]), t("."),
                    .footnote([paragraph(t("Eine "), t("Fußnote", .italic), t("."))]),
                    t(" Laut [knuth, lamport].")),
                paragraph(.image(ImportedImage(mediaID: "bild", width: 5 * 72 / 2.54)), alignment: .center),
                paragraph(t("Bild"), alignment: .center),
                paragraph(t("Text")),
                paragraph(t("Inhalt")),
            ])
        #expect(document.media["bild"] == ImportedMedia(fileName: "bild.png", data: Data([1, 2, 3])))
        let notes = document.notes.map(\.message)
        #expect(notes.contains { $0.contains("fehlt.png") })
        #expect(notes.contains { $0.contains("bibliography") })
        #expect(notes.contains { $0.contains("\\unbekannt") })
        #expect(notes.contains { $0.contains("seltsam") })
    }

    @Test func readsInputFilesInsideTheFolderOnly() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("latex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"\chapter{Eins}Text.\input{../../secret}"#.utf8)
            .write(to: folder.appendingPathComponent("chapters/one.tex"))
        try Data(
            #"""
            \documentclass{book}
            \begin{document}
            \input{chapters/one}
            \section{Teil}
            \end{document}
            """#.utf8
        ).write(to: folder.appendingPathComponent("main.tex"))
        let document = try LaTeXReader.read(contentsOf: folder.appendingPathComponent("main.tex"))
        #expect(
            document.blocks == [
                .heading(level: 1, [t("Eins")]),
                paragraph(t("Text.")),
                .heading(level: 2, [t("Teil")]),
            ])
        #expect(document.notes.map(\.message).contains { $0.contains("../../secret") })
    }

    @Test func survivesBrokenInput() {
        for source in [
            #"\begin{itemize}\item a"#, #"\textbf{offen"#, "$x", #"\begin{tabular}{ll} a & b"#, "}}{{", #"\"#,
        ] {
            _ = LaTeXReader.read(source)
        }
        // Recursive macros stop.
        let document = LaTeXReader.read(#"\def\a{\a x}\a"#)
        #expect(document.notes.map(\.message).contains { $0.contains("expanded too often") })
    }
}
