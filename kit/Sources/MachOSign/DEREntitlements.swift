// DER-форма прав для подписи (блоб CS_DER_ENTITLEMENTS, слот −7). С iOS 27.2 iosamfid не принимает подпись,
// у которой права есть только в XML: «validation failed because of missing DER entitlements»,
// 0xe8008029 «The code signature version is no longer supported». Формат — тот же, что у codesign:
//   70 { 02 01 01, b0 { 30 { 0c ключ, значение } … } }   (ключи по возрастанию; массив — 30, словарь — b0,
//   строка — 0c, целое — 02, булево — 01 01 ff/00, данные — 04). Сверено побайтно с кодеком codesign у четырёх
// подписанных Apple приложений (Xcode, OBS, CapCut, PlayCover).

import Foundation

public enum DEREntitlements {
    // nil — plist не разобрался (тогда DER-блоб не пишется).
    public static func encode(xml: [UInt8]) -> [UInt8]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(xml), format: nil),
              let entitlements = plist as? [String: Any] else { return nil }
        return tagged(0x70, [0x02, 0x01, 0x01] + value(entitlements))
    }

    static func tagged(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag] + length(body.count) + body }

    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = [], rest = count
        while rest > 0 { bytes.insert(UInt8(rest & 0xff), at: 0); rest >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func value(_ any: Any) -> [UInt8] {
        if let number = any as? NSNumber {
            // Plist-булево приходит как CFBoolean: это NSNumber, но не целое.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return tagged(0x01, [number.boolValue ? 0xff : 0x00]) }
            return tagged(0x02, integer(number.int64Value))
        }
        if let text = any as? String { return tagged(0x0c, Array(text.utf8)) }
        if let list = any as? [Any] { return tagged(0x30, list.flatMap(value)) }
        if let dict = any as? [String: Any] {
            var body: [UInt8] = []
            for key in dict.keys.sorted() {
                var entry = tagged(0x0c, Array(key.utf8))
                entry += value(dict[key] as Any)
                body += tagged(0x30, entry)
            }
            return tagged(0xb0, body)
        }
        if let data = any as? Data { return tagged(0x04, [UInt8](data)) }
        return tagged(0x0c, Array(String(describing: any).utf8))
    }

    // Минимальное число байт в дополнительном коде (как INTEGER в DER).
    static func integer(_ value: Int64) -> [UInt8] {
        var bytes: [UInt8] = [], rest = value
        for _ in 0..<8 { bytes.insert(UInt8(truncatingIfNeeded: rest), at: 0); rest >>= 8 }
        while bytes.count > 1,
              (bytes[0] == 0x00 && bytes[1] < 0x80) || (bytes[0] == 0xff && bytes[1] >= 0x80) {
            bytes.removeFirst()
        }
        return bytes
    }
}
