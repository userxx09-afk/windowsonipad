//
// Copyright © 2026 WinPad contributors. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

import XCTest
@testable import UTM

/// The one-tap Windows preset produces a Windows 11 on ARM machine sized for the iPad.
@MainActor
final class WindowsQuickSetupTests: XCTestCase {
    private let gib: UInt64 = 1_073_741_824

    func testMemoryTiersFollowDeviceRam() {
        XCTAssertEqual(WindowsQuickSetup.recommendedMemoryMib(physicalMemory: 8 * gib, availableMemory: 0), 4096)
        XCTAssertEqual(WindowsQuickSetup.recommendedMemoryMib(physicalMemory: 12 * gib, availableMemory: 0), 6144)
        XCTAssertEqual(WindowsQuickSetup.recommendedMemoryMib(physicalMemory: 16 * gib, availableMemory: 0), 8192)
    }

    func testMemoryIsCappedByProcessLimit() {
        // 16 GB iPad signed without the increased memory limit: ~10 GB available
        XCTAssertEqual(WindowsQuickSetup.recommendedMemoryMib(physicalMemory: 16 * gib, availableMemory: 10 * gib), 6144)
        // without the entitlement, fit the guest inside the ~3 GB budget
        XCTAssertEqual(WindowsQuickSetup.recommendedMemoryMib(physicalMemory: 8 * gib, availableMemory: 3 * gib), 2048)
        XCTAssertFalse(WindowsQuickSetup.hasEnoughMemory(availableMemory: 3 * gib))
        XCTAssertTrue(WindowsQuickSetup.hasEnoughMemory(availableMemory: 8 * gib))
    }

    func testCpuCountLeavesHostCores() {
        XCTAssertEqual(WindowsQuickSetup.recommendedCpuCount(activeProcessorCount: 4), 2)
        XCTAssertEqual(WindowsQuickSetup.recommendedCpuCount(activeProcessorCount: 8), 6)
        XCTAssertEqual(WindowsQuickSetup.recommendedCpuCount(activeProcessorCount: 10), 6)
    }

    func testX64ImagesAreFlagged() {
        XCTAssertTrue(WindowsQuickSetup.looksLikeX64Image(URL(fileURLWithPath: "/Win11_24H2_English_x64.iso")))
        XCTAssertFalse(WindowsQuickSetup.looksLikeX64Image(URL(fileURLWithPath: "/Win11_24H2_English_Arm64.iso")))
        XCTAssertFalse(WindowsQuickSetup.looksLikeX64Image(URL(fileURLWithPath: "/windows.iso")))
    }

    func testPresetGeneratesWindowsOnArmConfig() throws {
        let state = VMWizardState()
        let iso = URL(fileURLWithPath: "/Win11_Arm64.iso")
        WindowsQuickSetup.configure(state, bootImageURL: iso, physicalMemory: 16 * gib, availableMemory: 0, activeProcessorCount: 10)
        let config = try XCTUnwrap(try state.generateConfig() as? UTMQemuConfiguration)
        XCTAssertEqual(config.information.name, WindowsQuickSetup.defaultName)
        XCTAssertEqual(config.system.architecture, .aarch64)
        XCTAssertEqual(config.system.target.rawValue, QEMUTarget_aarch64.virt.rawValue)
        XCTAssertEqual(config.system.memorySize, 8192)
        XCTAssertEqual(config.system.cpuCount, 6)
        XCTAssertFalse(config.qemu.hasHypervisor)
        XCTAssertTrue(config.qemu.hasUefiBoot)
        XCTAssertTrue(config.qemu.hasTPMDevice)
        XCTAssertTrue(config.qemu.hasRTCLocalTime)
        XCTAssertTrue(state.isGuestToolsInstallRequested)
        XCTAssertTrue(config.drives.contains { $0.imageURL == iso })
        let disk = try XCTUnwrap(config.drives.first { $0.imageType == .disk && $0.imageURL == nil })
        XCTAssertEqual(disk.interface, .nvme)
        XCTAssertEqual(disk.sizeMib, WindowsQuickSetup.storageSizeGib * 1024)
    }

    func testRepairUpdatesOlderWindowsVMs() throws {
        let state = VMWizardState()
        WindowsQuickSetup.configure(state, bootImageURL: URL(fileURLWithPath: "/tmp/Win11_ARM64.iso"),
                                    physicalMemory: 16 * gib, availableMemory: 0, activeProcessorCount: 10)
        let config = try XCTUnwrap(try state.generateConfig() as? UTMQemuConfiguration)
        XCTAssertTrue(WindowsQuickSetup.isWindowsVM(config))
        config.system.cpu = QEMUCPU_aarch64.cortex_a72
        XCTAssertTrue(WindowsQuickSetup.repair(config))
        XCTAssertEqual(config.system.cpu.rawValue, QEMUCPU_aarch64.cortex_a76.rawValue)
        XCTAssertTrue(config.qemu.hasDebugLog)
        // a second pass has nothing left to change
        XCTAssertFalse(WindowsQuickSetup.repair(config))
    }

    #if os(iOS) || os(visionOS)
    func testStikDebugLinkNamesTheUTMScript() throws {
        let url = try XCTUnwrap(WindowsQuickSetup.stikDebugJITURL)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "stikdebug")
        XCTAssertEqual(components.host, "enable-jit")
        XCTAssertEqual(components.queryItems?.first { $0.name == "script-name" }?.value, "legacy.js")
        XCTAssertNotNil(components.queryItems?.first { $0.name == "bundle-id" }?.value)
    }
    #endif
}
