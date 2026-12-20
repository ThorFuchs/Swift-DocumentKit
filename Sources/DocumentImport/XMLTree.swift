import Foundation

#if canImport(FoundationXML)
import FoundationXML
#endif

/// An XML element with its attributes, children and text, matched by local
/// name: `w:p` and `p` are the same element, whatever the prefix.
struct XMLNode: Sendable {
    enum Child: Sendable {
        case element(XMLNode)
        case text(String)
    }

    /// The local name, without prefix.
    var name: String
    /// Attributes by local name.
    var attributes: [String: String]
    var children: [Child]

    /// The child elements.
    var elements: [XMLNode] {
        children.compactMap { if case .element(let node) = $0 { node } else { nil } }
    }

    func attribute(_ name: String) -> String? { attributes[name] }

    func child(_ name: String) -> XMLNode? {
        for case .element(let node) in children where node.name == name { return node }
        return nil
    }

    func children(_ name: String) -> [XMLNode] { elements.filter { $0.name == name } }

    /// The first element of that name below this one, depth first.
    func descendant(_ name: String) -> XMLNode? {
        for case .element(let node) in children {
            if node.name == name { return node }
            if let found = node.descendant(name) { return found }
        }
        return nil
    }

    func descendants(_ name: String) -> [XMLNode] {
        var result: [XMLNode] = []
        for case .element(let node) in children {
            if node.name == name { result.append(node) }
            result += node.descendants(name)
        }
        return result
    }

    /// All text below this element, as written.
    var text: String {
        children.map { child in
            switch child {
            case .element(let node): node.text
            case .text(let string): string
            }
        }.joined()
    }

    /// The `val` attribute of a child, as in `<w:pStyle w:val="Heading1"/>`.
    func value(of childName: String) -> String? { child(childName)?.attribute("val") }

    /// Whether an on/off property such as `<w:b/>` is on: present, and its
    /// `val` isn't `0`, `false` or `off`.
    func isOn(_ childName: String) -> Bool? {
        guard let property = child(childName) else { return nil }
        guard let value = property.attribute("val")?.lowercased() else { return true }
        return !["0", "false", "off", "none"].contains(value)
    }

    static func parse(_ data: Data) throws -> XMLNode {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = builder.root else {
            throw DocxReader.Error.invalidPackage(parser.parserError?.localizedDescription ?? "unreadable XML")
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNode?
        private var stack: [XMLNode] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            var attributes: [String: String] = [:]
            for (key, value) in attributeDict { attributes[Self.local(key)] = value }
            stack.append(XMLNode(name: Self.local(elementName), attributes: attributes, children: []))
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
        ) {
            guard let node = stack.popLast() else { return }
            if stack.isEmpty { root = node } else { stack[stack.count - 1].children.append(.element(node)) }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            if case .text(let previous)? = stack[stack.count - 1].children.last {
                stack[stack.count - 1].children[stack[stack.count - 1].children.count - 1] = .text(previous + string)
            } else {
                stack[stack.count - 1].children.append(.text(string))
            }
        }

        private static func local(_ name: String) -> String {
            guard let colon = name.lastIndex(of: ":") else { return name }
            return String(name[name.index(after: colon)...])
        }
    }
}
