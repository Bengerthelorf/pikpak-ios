#if !arch(wasm32)
import Foundation
import SwiftSoup

extension CatalogRule {
    func parse(_ data: Data, section: String) throws -> [Values] {
        guard data.count <= 2 << 20 else { throw PikError.oversized }
        let block = rule[section]
        let fields = block["fields"].members
        guard fields.count <= 32 else { throw PikError.invalidInput }
        if block["format"].text == "json" {
            let root = try JSON(data: data)
            let rows = section == "details" ? [root] : try Self.values(root, path: block["items"].text)
            return try rows.prefix(80).map { row in
                var result = Values()
                for (field, definition) in fields {
                    let values = try Self.values(row, path: definition["path"].text)
                    result[field] = values.compactMap { $0.text.trimmed.nonempty }.unique { $0 }
                }
                return result
            }
        }
        guard let source = String(data: data, encoding: .utf8) else { throw PikError.malformed }
        let page = try SwiftSoup.parse(source, base.absoluteString)
        let items: [Element] = section == "details" ? [page] : try Self.select(page, expression: block["items"].text)
        return try items.prefix(80).map { item in
            let ctx = try Self.context(item, rule: block["context"])
            var result = Values()
            for (field, definition) in fields {
                if definition["fromContext"].flag == true && ctx == nil { continue }
                let parent = definition["fromContext"].flag == true ? (ctx ?? item) : item
                result[field] = try Self.read(parent, definition)
            }
            let portraits = block["portraits"]
            if portraits["items"] != .null {
                let nameDef = portraits["namesByKey"]
                var names = [String: String]()
                if let expr = nameDef["items"].text.nonempty {
                    let rows = try Self.select(nameDef["fromContext"].flag == true ? (ctx ?? item) : item, expression: expr)
                    for row in rows.prefix(80) {
                        if let key = try Self.read(row, nameDef["key"]).first, let name = try Self.read(row, nameDef["name"]).first {
                            names[key] = name
                        }
                    }
                }
                let parent = portraits["fromContext"].flag == true ? (ctx ?? item) : item
                let rows = try Self.select(parent, expression: portraits["items"].text)
                for row in rows.prefix(80) {
                    let key = try Self.read(row, portraits["key"]).first ?? ""
                    let label = try Self.read(row, portraits["name"]).first
                    if let name = names[key] ?? label, let image = try Self.read(row, portraits["url"]).first {
                        result["portrait:" + name] = [image]
                    }
                }
            }
            return result
        }
    }

    private static func values(_ value: JSON, path: String) throws -> [JSON] {
        let keys = path.split(separator: ".")
        guard !keys.isEmpty, keys.count <= 12 else { throw PikError.invalidInput }
        var values = [value]
        for key in keys {
            var next = [JSON]()
            for object in values {
                let child = object[String(key)]
                if case .array(let array) = child { next += array.prefix(256 - next.count) }
                else if child != .null { next.append(child) }
                if next.count >= 256 { break }
            }
            values = next
        }
        return values
    }

    private static func context(_ parent: Element, rule: JSON) throws -> Element? {
        guard let expression = rule["select"].text.nonempty else { return parent }
        let target = rule["textEquals"].text
        let count = rule["parents"].integer ?? 0
        guard (0...8).contains(count) else { throw PikError.invalidInput }
        let matches = try select(parent, expression: expression)
        var item = matches.first(where: { target.isEmpty || $0.ownText().trimmed == target })
        for _ in 0..<count { item = item?.parent() }
        return item
    }

    private static func select(_ parent: Element, expression: String) throws -> [Element] {
        guard expression.utf8.count <= 300, !expression.lowercased().contains(":matches"),
              expression.filter({ $0 == "(" }).count <= 4, !expression.contains("~=") else { throw PikError.invalidInput }
        if expression.isEmpty { return [parent] }
        return try parent.select(expression).array()
    }

    private static func read(_ item: Element, _ definition: JSON) throws -> [String] {
        let elements = try select(item, expression: definition["select"].text)
        var output = [String]()
        for element in elements.prefix(80) {
            var value: String
            if let attribute = definition["attr"].text.nonempty {
                value = try element.attr(attribute)
            } else {
                switch definition["read"].text {
                case "ownText": value = element.ownText()
                case "nextText": value = (element.nextSibling() as? TextNode)?.text() ?? ""
                default: value = try element.text()
                }
            }
            if definition["afterColon"].flag == true, let index = value.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                value = String(value[value.index(after: index)...])
            }
            if definition["as"].text == "lastPathSegment" { value = URL(string: value)?.lastPathComponent ?? "" }
            if let text = value.trimmed.nonempty { output.append(String(text.prefix(8192))) }
        }
        return output.unique { $0 }
    }
}
#endif
