import Foundation

enum WindowsFileTypeLookup {
    static func mimeType(forExtension ext: String, readValue: (String, String) -> String? = WindowsFileTypeLookup.stringValue) -> String? {
        guard let ext = normalizedExtension(ext) else { return nil }
        return readValue("Content Type", "." + ext).flatMap(normalizedType)
    }

    static func filenameExtension(forMIMEType type: String, readValue: (String, String) -> String? = WindowsFileTypeLookup.stringValue) -> String? {
        guard let type = normalizedType(type) else { return nil }
        return readValue("Extension", "MIME\\Database\\Content Type\\" + type).flatMap(normalizedExtension)
    }

    private static func normalizedExtension(_ value: String) -> String? {
        let ext = value.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "." }).lowercased()
        guard !ext.isEmpty, !ext.contains(".."), !ext.utf8.contains(where: { "/\\\0".utf8.contains($0) }) else { return nil }
        return ext
    }

    private static func normalizedType(_ value: String) -> String? {
        let type = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = type.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !type.contains(".."), parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || "!#$&^_.+-".utf8.contains($0) }
        }) else { return nil }
        return type
    }
    private static func stringValue(_ name: String, _ path: String) -> String? {
        #if os(Windows)
        return WindowsRegistry.rawValue(name, in: HKEY_CLASSES_ROOT, at: path, access: REGSAM(KEY_QUERY_VALUE | KEY_WOW64_64KEY))
            .flatMap { WindowsRegistry.decodeString(type: $0.0, bytes: $0.1) }
        #else
        return nil
        #endif
    }
}

#if os(Windows)
import WinSDK

enum WindowsRegistry {
    static let maximumValueBytes = 65_536

    static func openKey(_ root: HKEY?, at path: String, access: REGSAM) -> HKEY? {
        var key: HKEY?
        let wide = Array(path.utf16) + [0]
        guard RegOpenKeyExW(root, wide, 0, access, &key) == ERROR_SUCCESS else { return nil }
        return key
    }

    static func rawValue(_ name: String, in root: HKEY?, at path: String, access: REGSAM) -> (DWORD, [UInt8])? {
        guard let key = openKey(root, at: path, access: access) else { return nil }
        defer { RegCloseKey(key) }
        let wideName = Array(name.utf16) + [0]
        var type: DWORD = 0, size: DWORD = 0
        guard RegQueryValueExW(key, wideName, nil, &type, nil, &size) == ERROR_SUCCESS,
              size > 0, Int(size) <= maximumValueBytes else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(size)), actual = size
        guard RegQueryValueExW(key, wideName, nil, &type, &bytes, &actual) == ERROR_SUCCESS else { return nil }
        return (type, Array(bytes.prefix(Int(actual))))
    }

    static func decodeString(type: DWORD, bytes: [UInt8]) -> String? {
        guard type == DWORD(REG_SZ) || type == DWORD(REG_EXPAND_SZ), bytes.count >= 2 else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        for index in 0..<(bytes.count / 2) {
            let unit = UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8)
            if unit == 0 { break }
            units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
    }
}
#endif
