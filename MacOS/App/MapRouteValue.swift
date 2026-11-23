import Foundation

/// 保留原版路线中 macOS 页面未编辑的字段，包括作者、标签和点位扩展参数。
enum MapRouteValue: Codable, Equatable, Sendable {
    case object([String: Self])
    case array([Self])
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let object = try? value.decode([String: Self].self) { self = .object(object) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let integer = try? value.decode(Int64.self) { self = .integer(integer) }
        else { self = .number(try value.decode(Double.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case let .object(object): try value.encode(object)
        case let .array(array): try value.encode(array)
        case let .string(string): try value.encode(string)
        case let .integer(integer): try value.encode(integer)
        case let .number(number): try value.encode(number)
        case let .bool(bool): try value.encode(bool)
        case .null: try value.encodeNil()
        }
    }

    var object: [String: Self]? {
        if case let .object(object) = self { return object }
        return nil
    }

    var array: [Self]? {
        if case let .array(array) = self { return array }
        return nil
    }

    var string: String? {
        if case let .string(string) = self { return string }
        return nil
    }

    var number: Double? {
        switch self {
        case let .number(number): number
        case let .integer(integer): Double(integer)
        default: nil
        }
    }
}
