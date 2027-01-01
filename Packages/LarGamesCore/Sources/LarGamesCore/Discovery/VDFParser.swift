import Foundation

public enum VDFValue: Sendable, Equatable {
    case string(String)
    case object([String: VDFValue])

    public var stringValue: String? {
        guard case let .string(s) = self else { return nil }
        return s
    }

    public var objectValue: [String: VDFValue]? {
        guard case let .object(dict) = self else { return nil }
        return dict
    }

    /// Case-insensitive key lookup matching Valve KeyValues semantics.
    public subscript(_ key: String) -> VDFValue? {
        guard case let .object(dict) = self else { return nil }
        if let exact = dict[key] { return exact }
        let lowered = key.lowercased()
        return dict.first { $0.key.lowercased() == lowered }?.value
    }
}

public enum VDFParserError: Error, LocalizedError, Sendable, Equatable {
    case unexpectedEndOfInput
    case unexpectedToken(String)
    case unterminatedString

    public var errorDescription: String? {
        switch self {
        case .unexpectedEndOfInput: return "Unexpected end of VDF input."
        case let .unexpectedToken(tok): return "Unexpected VDF token: \(tok)"
        case .unterminatedString: return "Unterminated quoted string in VDF."
        }
    }
}

/// Strictly read-only Valve KeyValues (text VDF / ACF) parser.
/// Never parses or touches binary AppInfo V42 caches or mutates Steam configs.
public enum VDFParser: Sendable {
    public static func parse(_ text: String) throws -> [String: VDFValue] {
        var tokenizer = Tokenizer(text)
        let tokens = try tokenizer.tokenize()
        var index = 0
        return try parseObject(tokens: tokens, index: &index, expectingClosingBrace: false)
    }

    private enum Token: Equatable {
        case string(String)
        case openBrace
        case closeBrace
    }

    private struct Tokenizer {
        private let scalars: [UnicodeScalar]
        private var pos = 0

        init(_ text: String) {
            self.scalars = Array(text.unicodeScalars)
        }

        mutating func tokenize() throws -> [Token] {
            var result: [Token] = []
            while pos < scalars.count {
                skipWhitespaceAndComments()
                guard pos < scalars.count else { break }

                let ch = scalars[pos]
                if ch == "{" {
                    result.append(.openBrace)
                    pos += 1
                } else if ch == "}" {
                    result.append(.closeBrace)
                    pos += 1
                } else if ch == "\"" {
                    result.append(.string(try readQuotedString()))
                } else {
                    result.append(.string(readUnquotedToken()))
                }
            }
            return result
        }

        private mutating func skipWhitespaceAndComments() {
            while pos < scalars.count {
                let ch = scalars[pos]
                if ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == "\u{FEFF}" {
                    pos += 1
                } else if ch == "/" && pos + 1 < scalars.count && scalars[pos + 1] == "/" {
                    pos += 2
                    while pos < scalars.count && scalars[pos] != "\n" {
                        pos += 1
                    }
                } else {
                    break
                }
            }
        }

        private mutating func readQuotedString() throws -> String {
            pos += 1 // skip opening quote
            var out = String.UnicodeScalarView()
            while pos < scalars.count {
                let ch = scalars[pos]
                if ch == "\"" {
                    pos += 1
                    return String(out)
                } else if ch == "\\" {
                    pos += 1
                    guard pos < scalars.count else { throw VDFParserError.unterminatedString }
                    let esc = scalars[pos]
                    switch esc {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default: out.append(esc)
                    }
                    pos += 1
                } else {
                    out.append(ch)
                    pos += 1
                }
            }
            throw VDFParserError.unterminatedString
        }

        private mutating func readUnquotedToken() -> String {
            var out = String.UnicodeScalarView()
            while pos < scalars.count {
                let ch = scalars[pos]
                if ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == "{" || ch == "}" || ch == "\"" {
                    break
                }
                out.append(ch)
                pos += 1
            }
            return String(out)
        }
    }

    private static func parseObject(
        tokens: [Token],
        index: inout Int,
        expectingClosingBrace: Bool
    ) throws -> [String: VDFValue] {
        var dict: [String: VDFValue] = [:]

        while index < tokens.count {
            let token = tokens[index]
            if token == .closeBrace {
                if expectingClosingBrace {
                    index += 1
                    return dict
                } else {
                    throw VDFParserError.unexpectedToken("}")
                }
            }

            guard case let .string(key) = token else {
                throw VDFParserError.unexpectedToken("{")
            }
            index += 1
            guard index < tokens.count else {
                throw VDFParserError.unexpectedEndOfInput
            }

            switch tokens[index] {
            case let .string(value):
                index += 1
                dict[key] = .string(value)
            case .openBrace:
                index += 1
                let nested = try parseObject(tokens: tokens, index: &index, expectingClosingBrace: true)
                dict[key] = .object(nested)
            case .closeBrace:
                throw VDFParserError.unexpectedToken("}")
            }
        }

        if expectingClosingBrace {
            throw VDFParserError.unexpectedEndOfInput
        }
        return dict
    }
}
