import XCTest
@testable import DeepCleanCore

/// Luật nhận diện ổ gắn ngoài cho khối "Ổ gắn ngoài" trên thanh menu.
final class ExternalVolumesTests: XCTestCase {
    typealias C = ExternalVolumes.Candidate

    func testUSBDriveIsExternal() {
        XCTAssertTrue(ExternalVolumes.isExternal(C(path: "/Volumes/Backup", isInternal: false, isEjectable: true,
                                                   deviceProtocol: "USB")))
    }

    func testThunderboltDriveWithUnknownInternalFlagButEjectableIsExternal() {
        XCTAssertTrue(ExternalVolumes.isExternal(C(path: "/Volumes/T7", isInternal: nil, isEjectable: true)))
    }

    func testBuiltInSDCardSlotIsExternal() {
        XCTAssertTrue(ExternalVolumes.isExternal(C(path: "/Volumes/CARD", isInternal: true, isRemovable: true,
                                                   deviceProtocol: "Secure Digital")))
    }

    func testStartupAndSystemVolumesAreNotExternal() {
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/", isInternal: true, isRootFileSystem: true)))
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/System/Volumes/Data", isInternal: false)))
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/Volumes/Second SSD", isInternal: true)))
    }

    func testDiskImagesAndNetworkSharesAreNotExternal() {
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/Volumes/Installer", isInternal: false, isEjectable: true,
                                                    deviceProtocol: "Disk Image")))
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/Volumes/Installer", isInternal: false, isEjectable: true,
                                                    deviceModel: "Disk Image")))
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/Volumes/NAS", isLocal: false, isInternal: false,
                                                    isEjectable: true)))
    }

    func testHiddenOrUnbrowsableVolumesAreSkipped() {
        XCTAssertFalse(ExternalVolumes.isExternal(C(path: "/Volumes/Recovery", isInternal: false, isBrowsable: false)))
    }

    func testFixedMediaUSBDriveCanStillBeEjected() {
        // Ổ cứng USB thật: macOS báo media "Fixed", ejectable/removable đều false.
        let usbHDD = C(path: "/Volumes/Backup4T", isInternal: false, isRemovable: false, isEjectable: false,
                       deviceProtocol: "USB")
        XCTAssertTrue(ExternalVolumes.isExternal(usbHDD))
        XCTAssertTrue(ExternalVolumes.canEject(usbHDD))
    }

    func testInternalCardSlotEjectsOnlyWhenRemovable() {
        XCTAssertTrue(ExternalVolumes.canEject(C(path: "/Volumes/CARD", isInternal: true, isRemovable: true)))
        XCTAssertFalse(ExternalVolumes.canEject(C(path: "/Volumes/Second SSD", isInternal: true)))
    }

    func testShortFormatUsesFileSystemNameNotLocalizedDescription() {
        func vol(_ fs: String?, _ format: String? = nil) -> ExternalVolume {
            ExternalVolume(url: URL(fileURLWithPath: "/Volumes/X"), name: "X", total: 1, available: 0,
                           format: format, fileSystem: fs)
        }
        XCTAssertEqual(vol("apfs").shortFormat, "APFS")
        XCTAssertEqual(vol("exfat", "ExFAT").shortFormat, "exFAT")
        XCTAssertEqual(vol("msdos", "MS-DOS (FAT32)").shortFormat, "FAT32")
        XCTAssertEqual(vol("hfs", "Mac OS mở rộng (Có nhật ký)").shortFormat, "HFS+")
        XCTAssertEqual(vol("ntfs").shortFormat, "NTFS")
        XCTAssertEqual(vol("udf").shortFormat, "UDF")
        XCTAssertEqual(vol(nil, "ExFAT").shortFormat, "ExFAT")
        XCTAssertNil(vol(nil).shortFormat)
    }

    func testReadNeverIncludesStartupDisk() {
        XCTAssertFalse(ExternalVolumes.read().contains { $0.url.path == "/" })
    }
}
