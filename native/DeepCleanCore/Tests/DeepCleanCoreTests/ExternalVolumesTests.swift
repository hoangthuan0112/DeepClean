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

    func testReadNeverIncludesStartupDisk() {
        XCTAssertFalse(ExternalVolumes.read().contains { $0.url.path == "/" })
    }
}
