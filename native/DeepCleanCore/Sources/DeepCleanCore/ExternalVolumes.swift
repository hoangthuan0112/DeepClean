import Foundation
import DiskArbitration

/// Một ổ gắn ngoài đang mount (USB, Thunderbolt, thẻ nhớ…). Ổ mạng và ảnh đĩa (.dmg) không tính.
public struct ExternalVolume: Sendable, Equatable, Identifiable {
    public let url: URL
    public let name: String
    public let total: Int64
    public let available: Int64
    /// Định dạng do hệ thống báo, vd. "APFS", "ExFAT", "MS-DOS (FAT32)" (theo ngôn ngữ máy).
    public let format: String?
    /// Tên hệ thống tệp, vd. "apfs", "exfat", "msdos" — không phụ thuộc ngôn ngữ.
    public let fileSystem: String?
    /// Cổng kết nối theo DiskArbitration, vd. "USB", "Thunderbolt", "Secure Digital".
    public let connection: String?
    public let ejectable: Bool
    public let readOnly: Bool

    public var id: String { url.path }
    public var space: DiskSpace { DiskSpace(name: name, total: total, available: available) }
    public var usedFraction: Double { space.usedFraction }

    /// Tên định dạng ngắn cho badge: "APFS", "exFAT", "FAT32", "HFS+", "NTFS".
    public var shortFormat: String? {
        switch fileSystem?.lowercased() {
        case "apfs": return "APFS"
        case "exfat": return "exFAT"
        case "msdos": return "FAT32"
        case "hfs": return "HFS+"
        case "ntfs": return "NTFS"
        case let other?: return other.isEmpty ? format : other.uppercased()
        case nil: return format
        }
    }

    public init(url: URL, name: String, total: Int64, available: Int64, format: String? = nil,
                fileSystem: String? = nil, connection: String? = nil, ejectable: Bool = true, readOnly: Bool = false) {
        self.url = url; self.name = name; self.total = total; self.available = available
        self.format = format; self.fileSystem = fileSystem; self.connection = connection; self.ejectable = ejectable; self.readOnly = readOnly
    }
}

public enum ExternalVolumes {
    /// Thông tin thô của một volume, tách riêng để luật lọc kiểm thử được mà không cần cắm ổ.
    public struct Candidate: Sendable, Equatable {
        public var path: String
        public var isLocal: Bool
        public var isInternal: Bool?
        public var isRemovable: Bool
        public var isEjectable: Bool
        public var isBrowsable: Bool
        public var isRootFileSystem: Bool
        /// DADeviceProtocol / DADeviceModel, dùng để nhận ra ảnh đĩa.
        public var deviceProtocol: String?
        public var deviceModel: String?
        public init(path: String, isLocal: Bool = true, isInternal: Bool? = false, isRemovable: Bool = false,
                    isEjectable: Bool = false, isBrowsable: Bool = true, isRootFileSystem: Bool = false,
                    deviceProtocol: String? = nil, deviceModel: String? = nil) {
            self.path = path; self.isLocal = isLocal; self.isInternal = isInternal; self.isRemovable = isRemovable
            self.isEjectable = isEjectable; self.isBrowsable = isBrowsable; self.isRootFileSystem = isRootFileSystem
            self.deviceProtocol = deviceProtocol; self.deviceModel = deviceModel
        }
    }

    /// Có phải ổ vật lý gắn ngoài không: bỏ ổ khởi động, volume hệ thống, ổ mạng và ảnh đĩa.
    public static func isExternal(_ c: Candidate) -> Bool {
        guard c.isLocal, c.isBrowsable, !c.isRootFileSystem, c.path != "/",
              !c.path.hasPrefix("/System/Volumes/") else { return false }
        if c.deviceProtocol == "Disk Image" || c.deviceModel == "Disk Image" { return false }
        if c.isInternal == true { return c.isRemovable || c.isEjectable }  // khe thẻ SD trong máy
        return c.isInternal == false || c.isRemovable || c.isEjectable
    }

    /// Có đẩy ra được không. Ổ cứng USB / Thunderbolt thường báo media "Fixed" nên cả
    /// ejectable lẫn removable đều false, nhưng Finder vẫn đẩy được vì tháo cả ổ vật lý:
    /// mọi ổ gắn ngoài đều tính là đẩy được. Ổ gắn trong (khe thẻ SD) theo hai cờ đó.
    public static func canEject(_ c: Candidate) -> Bool {
        c.isEjectable || c.isRemovable || c.isInternal == false
    }

    private static let keys: [URLResourceKey] = [
        .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedFormatDescriptionKey,
        .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
        .volumeIsBrowsableKey, .volumeIsRootFileSystemKey, .volumeIsReadOnlyKey, .volumeTypeNameKey,
    ]

    /// Liệt kê ổ gắn ngoài đang mount, xếp theo tên. Chỉ đọc, không cần quyền đặc biệt.
    public static func read() -> [ExternalVolume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        let session = DASessionCreate(kCFAllocatorDefault)
        return urls.compactMap { url -> ExternalVolume? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let device = session.flatMap { description(of: url, in: $0) }
            let candidate = Candidate(
                path: url.path, isLocal: v.volumeIsLocal ?? true, isInternal: v.volumeIsInternal,
                isRemovable: v.volumeIsRemovable ?? false, isEjectable: v.volumeIsEjectable ?? false,
                isBrowsable: v.volumeIsBrowsable ?? true, isRootFileSystem: v.volumeIsRootFileSystem ?? false,
                deviceProtocol: device?[kDADiskDescriptionDeviceProtocolKey as String] as? String,
                deviceModel: (device?[kDADiskDescriptionDeviceModelKey as String] as? String)?
                    .trimmingCharacters(in: .whitespaces))
            guard isExternal(candidate), let total = v.volumeTotalCapacity, total > 0 else { return nil }
            // exFAT/FAT không có "important usage": lùi về dung lượng trống thường.
            let available = v.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
                ?? Int64(v.volumeAvailableCapacity ?? 0)
            return ExternalVolume(url: url, name: v.volumeLocalizedName ?? url.lastPathComponent,
                                  total: Int64(total), available: available,
                                  format: v.volumeLocalizedFormatDescription, fileSystem: v.volumeTypeName,
                                  connection: candidate.deviceProtocol,
                                  ejectable: canEject(candidate),
                                  readOnly: v.volumeIsReadOnly ?? false)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func description(of url: URL, in session: DASession) -> [String: Any]? {
        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else { return nil }
        return DADiskCopyDescription(disk) as? [String: Any]
    }
}
