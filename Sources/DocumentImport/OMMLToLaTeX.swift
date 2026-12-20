import Foundation

/// Converts Office Math (OMML, the `m:` elements in Word documents) to LaTeX
/// in the dialect KaTeX reads.
///
/// Covers fractions, scripts, roots, delimiters, n-ary operators (sums,
/// integrals), functions, accents, bars, braces, limits, matrices and
/// equation arrays. Anything else keeps its content.
enum OMMLToLaTeX {
    /// The LaTeX for an `m:oMath` element.
    static func convert(_ node: XMLNode) -> String {
        content(node).trimmingCharacters(in: .whitespaces)
    }

    private static func content(_ node: XMLNode) -> String {
        node.elements.map(element).joined()
    }

    private static func group(_ node: XMLNode?) -> String {
        "{" + (node.map(content) ?? "") + "}"
    }

    private static func element(_ node: XMLNode) -> String {
        switch node.name {
        case "r":
            return run(node)
        case "f":
            let numerator = group(node.child("num"))
            let denominator = group(node.child("den"))
            switch node.child("fPr")?.value(of: "type") {
            case "lin": return numerator + "/" + denominator
            case "noBar": return "\\binom" + numerator + denominator
            default: return "\\frac" + numerator + denominator
            }
        case "sSup":
            return base(node.child("e")) + "^" + group(node.child("sup"))
        case "sSub":
            return base(node.child("e")) + "_" + group(node.child("sub"))
        case "sSubSup":
            return base(node.child("e")) + "_" + group(node.child("sub")) + "^" + group(node.child("sup"))
        case "sPre":
            return "{}_" + group(node.child("sub")) + "^" + group(node.child("sup")) + base(node.child("e"))
        case "rad":
            let hidden = node.child("radPr")?.isOn("degHide") == true
            let degree = node.child("deg").map(content) ?? ""
            let radicand = group(node.child("e"))
            return hidden || degree.isEmpty ? "\\sqrt" + radicand : "\\sqrt[" + degree + "]" + radicand
        case "d":
            return delimiter(node)
        case "nary":
            return nary(node)
        case "func":
            return function(node.child("fName")) + group(node.child("e"))
        case "acc":
            let accent = node.child("accPr")?.value(of: "chr") ?? "\u{0302}"
            return (accents[accent] ?? "\\hat") + group(node.child("e"))
        case "bar":
            let bottom = node.child("barPr")?.value(of: "pos") == "bot"
            return (bottom ? "\\underline" : "\\overline") + group(node.child("e"))
        case "groupChr":
            let properties = node.child("groupChrPr")
            let character = properties?.value(of: "chr") ?? "\u{23DF}"
            let top = properties?.value(of: "pos") == "top" || character == "\u{23DE}"
            return (top ? "\\overbrace" : "\\underbrace") + group(node.child("e"))
        case "limLow":
            let base = content(node.child("e") ?? node)
            let limit = group(node.child("lim"))
            if ["\\lim", "\\max", "\\min", "\\sup", "\\inf"].contains(base) { return base + "_" + limit }
            return "\\underset" + limit + "{" + base + "}"
        case "limUpp":
            return "\\overset" + group(node.child("lim")) + group(node.child("e"))
        case "m":
            let rows = node.children("mr").map { row in row.children("e").map(content).joined(separator: " & ") }
            return "\\begin{matrix}" + rows.joined(separator: " \\\\ ") + "\\end{matrix}"
        case "eqArr":
            let rows = node.children("e").map(content)
            return "\\begin{gathered}" + rows.joined(separator: " \\\\ ") + "\\end{gathered}"
        case "borderBox":
            return "\\boxed" + group(node.child("e"))
        case "box", "phant", "e", "num", "den", "sub", "sup", "deg", "lim", "fName", "oMath":
            return content(node)
        case "rPr", "fPr", "sSupPr", "sSubPr", "sSubSupPr", "radPr", "dPr", "naryPr", "funcPr", "accPr", "barPr",
            "groupChrPr", "limLowPr", "limUppPr", "mPr", "eqArrPr", "boxPr", "borderBoxPr", "phantPr", "ctrlPr",
            "sPrePr", "oMathParaPr":
            return ""
        default:
            return content(node)
        }
    }

    /// A base that takes scripts: braced unless it is a single character
    /// or command.
    private static func base(_ node: XMLNode?) -> String {
        let value = node.map(content) ?? ""
        if value.count == 1 || (value.hasPrefix("\\") && value.dropFirst().allSatisfy(\.isLetter)) { return value }
        return "{" + value + "}"
    }

    private static func run(_ node: XMLNode) -> String {
        let text = node.children("t").map(\.text).joined()
        let properties = node.child("rPr")
        let normal = properties?.isOn("nor") == true || properties?.value(of: "sty") == "p"
        let escaped = text.map(escape).joined()
        if normal, text.count > 1, text.allSatisfy(\.isLetter) {
            return functions.contains(text) ? "\\" + text + " " : "\\mathrm{" + escaped + "}"
        }
        return escaped
    }

    private static func function(_ node: XMLNode?) -> String {
        guard let node else { return "" }
        let name = node.descendants("t").map(\.text).joined().trimmingCharacters(in: .whitespaces)
        if functions.contains(name) { return "\\" + name + " " }
        if !name.isEmpty, name.allSatisfy(\.isLetter) { return "\\operatorname{" + name + "}" }
        return content(node)
    }

    private static func delimiter(_ node: XMLNode) -> String {
        let properties = node.child("dPr")
        let open = properties?.child("begChr").map { $0.attribute("val") ?? "" } ?? "("
        let close = properties?.child("endChr").map { $0.attribute("val") ?? "" } ?? ")"
        let separator = properties?.child("sepChr").map { $0.attribute("val") ?? "" } ?? "|"
        let inner = node.children("e").map(content).joined(separator: fence(separator, side: .middle))
        return "\\left" + fence(open, side: .left) + inner + "\\right" + fence(close, side: .right)
    }

    private enum Side { case left, middle, right }

    private static func fence(_ character: String, side: Side) -> String {
        switch character {
        case "": return side == .middle ? "" : "."
        case "{": return "\\{"
        case "}": return "\\}"
        case "|": return side == .middle ? "\\mid " : "|"
        case "‖": return "\\|"
        case "⟨", "〈": return "\\langle "
        case "⟩", "〉": return "\\rangle "
        case "⌊": return "\\lfloor "
        case "⌋": return "\\rfloor "
        case "⌈": return "\\lceil "
        case "⌉": return "\\rceil "
        default: return character
        }
    }

    private static func nary(_ node: XMLNode) -> String {
        let properties = node.child("naryPr")
        let character = properties?.value(of: "chr") ?? "∫"
        var result = naryOperators[character] ?? character
        if properties?.isOn("subHide") != true, let sub = node.child("sub"), !content(sub).isEmpty {
            result += "_" + group(sub)
        }
        if properties?.isOn("supHide") != true, let sup = node.child("sup"), !content(sup).isEmpty {
            result += "^" + group(sup)
        }
        return result + group(node.child("e"))
    }

    private static func escape(_ character: Character) -> String {
        switch character {
        case "\\": "\\backslash "
        case "{", "}", "#", "$", "%", "&", "_": "\\" + String(character)
        case "^": "\\hat{}"
        case "~": "\\sim "
        default: String(character)
        }
    }

    private static let functions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
        "log", "ln", "lg", "exp", "lim", "max", "min", "sup", "inf", "det", "dim", "ker", "deg", "gcd", "arg",
        "Pr", "hom",
    ]

    private static let naryOperators: [String: String] = [
        "∑": "\\sum", "∏": "\\prod", "∐": "\\coprod", "∫": "\\int", "∬": "\\iint", "∭": "\\iiint", "∮": "\\oint",
        "⋃": "\\bigcup", "⋂": "\\bigcap", "⋁": "\\bigvee", "⋀": "\\bigwedge", "⨁": "\\bigoplus", "⨂": "\\bigotimes",
    ]

    private static let accents: [String: String] = [
        "\u{0302}": "\\hat", "\u{0303}": "\\tilde", "\u{0307}": "\\dot", "\u{0308}": "\\ddot", "\u{20D7}": "\\vec",
        "\u{0304}": "\\bar", "\u{0305}": "\\bar", "\u{0301}": "\\acute", "\u{0300}": "\\grave", "\u{030C}": "\\check",
        "\u{0306}": "\\breve",
    ]
}
