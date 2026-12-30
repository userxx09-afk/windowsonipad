//
// Copyright © 2026 WinPad contributors. All rights reserved.
// Based on UTM, Copyright © 2021 osy.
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

import Foundation

/// One-tap Windows 11 (ARM64) setup tuned for iPad.
///
/// Rather than building a configuration by hand, this fills in the regular
/// wizard state with the choices a Windows 11 install on iPad needs and lets
/// `VMWizardState.generateQemuConfig()` do the rest. That keeps the quick
/// setup in step with whatever the full wizard produces for Windows (NVMe
/// boot disk on ARM64, UEFI, TPM 2.0 with Secure Boot keys, local-time RTC,
/// GL display and the guest tools CD).
enum WindowsQuickSetup {
    static let defaultName = "Windows 11"
    /// Windows 11 needs 64 GB; the disk is a sparse QCOW2 so it only uses what Windows writes.
    static let storageSizeGib = 64
    /// Windows 11 refuses to install below 4 GB without the guest tools' unattend file.
    static let minimumMemoryMib = 4096
    /// Smallest guest we will create when iPadOS caps the app's memory. Setup still
    /// works because the guest tools' unattend file skips the 4 GB check, and a
    /// guest that fits is better than one iPadOS kills partway through boot.
    static let fallbackMemoryMib = 2048
    /// Most guest RAM on iPad, keeping all of it below the 4 GB guest address.
    ///
    /// The virt board's RAM starts at 1 GB. With more than 3 GB, the firmware moves
    /// itself above 4 GB at boot, and on iPad it then crashes about 50 ms in
    /// ("Synchronous Exception at 0x3FEEABD8", the relocated address without its top
    /// bits). The same firmware with 8 GB boots on Linux and macOS hosts, and WinPad VMs
    /// with 2 GB reached the firmware on iPad, so keep the guest within 3 GB there.
    static let maximumMemoryMibOnIPad = 3072
    /// JIT cache for the guest on iOS; see `tune(_:)`.
    static let jitCacheSizeMib = 256
    /// Free space needed before setup: the sparse disk grows to about 25 GB after install.
    static let recommendedFreeSpaceBytes: Int64 = 32 * 1_073_741_824

    /// Memory for the guest, from the device's RAM and the app's actual memory limit.
    ///
    /// - Parameters:
    ///   - physicalMemory: Bytes of RAM in the device.
    ///   - availableMemory: Bytes this process may still allocate (`os_proc_available_memory()`),
    ///     or 0 when unknown. Free signing accounts don't get the increased-memory-limit
    ///     entitlement, so this can be much lower than the physical RAM.
    /// - Returns: Guest memory in MiB, a multiple of 512.
    static func recommendedMemoryMib(physicalMemory: UInt64, availableMemory: UInt64) -> Int {
        let physicalMib = Int(physicalMemory / 1_048_576)
        let tier: Int
        if physicalMib <= 8 * 1024 {
            tier = 4096
        } else if physicalMib <= 12 * 1024 {
            tier = 6144
        } else {
            tier = 8192
        }
        guard availableMemory > 0 else {
            return tier
        }
        // QEMU itself and the JIT translation cache need headroom on top of guest RAM.
        let availableMib = Int(availableMemory / 1_048_576)
        let capped = (availableMib * 6 / 10) / 512 * 512
        return max(fallbackMemoryMib, min(tier, capped))
    }

    /// vCPUs for the guest. Multi-threaded TCG runs one host thread per vCPU, so we
    /// leave two cores for the UI, rendering and I/O threads.
    static func recommendedCpuCount(activeProcessorCount: Int) -> Int {
        max(2, min(6, activeProcessorCount - 2))
    }

    /// Whether the process can allocate enough memory for a usable Windows guest.
    static func hasEnoughMemory(availableMemory: UInt64) -> Bool {
        guard availableMemory > 0 else {
            return true // unknown, let the VM settings warning handle it
        }
        return Int(availableMemory / 1_048_576) * 6 / 10 >= minimumMemoryMib
    }

    /// Fill a wizard state with the Windows 11 on ARM preset.
    @MainActor
    static func configure(_ state: VMWizardState, bootImageURL: URL, name: String = defaultName,
                          physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                          availableMemory: UInt64 = currentAvailableMemory(),
                          activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount) {
        state.useVirtualization = false
        state.operatingSystem = .Windows
        state.legacyHardware = false
        state.systemArchitecture = .aarch64
        state.systemTarget = QEMUTarget_aarch64.virt
        state.setWindows10OrHigher(true)
        state.bootDevice = .cd
        state.bootImageURL = bootImageURL
        state.systemMemoryMib = recommendedMemoryMib(physicalMemory: physicalMemory, availableMemory: availableMemory)
        state.systemCpuCount = recommendedCpuCount(activeProcessorCount: activeProcessorCount)
        state.storageSizeGib = storageSizeGib
        state.isDisplayEnabled = true
        state.name = name
    }

    /// Adjustments applied to the generated configuration.
    ///
    /// The wizard gives Windows a GL display (`virtio-ramfb-gl`). On iPad the GL
    /// path can leave the guest on a black screen or stop QEMU at launch, so use
    /// the plain framebuffer instead. The installer ISO is copied into the VM.
    /// The debug log is on so a failed start can be
    /// diagnosed from VM settings.
    @MainActor
    static func tune(_ config: UTMQemuConfiguration) {
        #if os(iOS) || os(visionOS)
        if !config.displays.isEmpty, config.system.architecture == .aarch64 {
            config.displays[0].hardware = QEMUDisplayDevice_aarch64.virtio_ramfb
        }
        // Copy the installer ISO into the VM instead of linking to it. On iPad the
        // bookmark to a file picked from Files often fails to resolve when QEMU
        // starts (the same problem as the TPM data file), and the CD drive then
        // comes up empty, dropping the firmware into the UEFI shell.
        for i in config.drives.indices where config.drives[i].imageType == .cd && config.drives[i].isExternal && config.drives[i].imageURL != nil {
            config.drives[i].isExternal = false
            config.drives[i].isRawImage = true
            config.drives[i].isReadOnly = true
        }
        #endif
        // UTM's default ARM64 CPU without a hypervisor is a Cortex-A72 (ARMv8.0),
        // which Windows 11 24H2 and later refuse to boot on. The Cortex-A76 is
        // ARMv8.2 and avoids the pointer-authentication cost of "max" under TCG.
        if config.system.architecture == .aarch64 && !config.qemu.hasHypervisor {
            config.system.cpu = QEMUCPU_aarch64.cortex_a76
        }
        #if os(iOS) || os(visionOS)
        // On iOS 26 and later, StikDebug's script makes the JIT cache executable one
        // 16 KB page at a time through the debugger. The default cache is a quarter
        // of guest RAM (2 GB for an 8 GB guest, about 131,000 debugger writes), which
        // can hold the VM on "Display output is not active" for many minutes.
        if config.system.jitCacheSize == 0 {
            config.system.jitCacheSize = jitCacheSizeMib
        }
        config.system.memorySize = min(config.system.memorySize, maximumMemoryMibOnIPad)
        #endif
        config.qemu.hasDebugLog = true
    }

    // MARK: - One-tap launch

    /// Whether a configuration looks like a Windows 11 on ARM VM from the wizard or quick setup.
    @MainActor
    static func isWindowsVM(_ config: UTMQemuConfiguration) -> Bool {
        config.system.architecture == .aarch64 &&
        config.system.target.rawValue.hasPrefix("virt") &&
        config.qemu.hasUefiBoot &&
        config.qemu.hasTPMDevice
    }

    /// Brings a Windows VM made by an older WinPad up to the current iPad settings.
    /// - Returns: Whether anything changed, in which case the VM should be saved.
    @MainActor
    static func repair(_ config: UTMQemuConfiguration) -> Bool {
        guard isWindowsVM(config) else {
            return false
        }
        var changed = false
        if !config.qemu.hasHypervisor {
            let cpu = config.system.cpu.rawValue
            if cpu == config.system.architecture.cpuType.default.rawValue || cpu == QEMUCPU_aarch64.cortex_a72.rawValue {
                config.system.cpu = QEMUCPU_aarch64.cortex_a76
                changed = true
            }
        }
        #if os(iOS) || os(visionOS)
        if config.system.jitCacheSize == 0 || config.system.jitCacheSize > jitCacheSizeMib {
            config.system.jitCacheSize = jitCacheSizeMib
            changed = true
        }
        if config.system.memorySize > maximumMemoryMibOnIPad {
            config.system.memorySize = maximumMemoryMibOnIPad
            changed = true
        }
        if let display = config.displays.first, display.hardware.rawValue.hasSuffix("-gl") {
            config.displays[0].hardware = QEMUDisplayDevice_aarch64.virtio_ramfb
            changed = true
        }
        #endif
        if !config.qemu.hasDebugLog {
            config.qemu.hasDebugLog = true
            changed = true
        }
        return changed
    }

    /// Whether WinPad starts its Windows VM by itself when it opens with JIT on.
    static var isAutostartEnabled: Bool {
        UserDefaults.standard.object(forKey: "WinPadAutostart") as? Bool ?? true
    }

    #if os(iOS) || os(visionOS)
    private static let stikDebugHandOffKey = "WinPadLastStikDebugHandOff"

    /// Whether WinPad opens StikDebug by itself when it starts without JIT.
    static var isStikDebugHandOffEnabled: Bool {
        UserDefaults.standard.object(forKey: "WinPadStikDebugHandOff") as? Bool ?? true
    }

    /// A StikDebug link that relaunches this app with JIT, using StikDebug's script for UTM.
    ///
    /// StikDebug picks that script by itself only for an app named "UTM", so the link names it.
    static var stikDebugJITURL: URL? {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "stikdebug"
        components.host = "enable-jit"
        components.queryItems = [
            URLQueryItem(name: "bundle-id", value: bundleID),
            URLQueryItem(name: "script-name", value: "legacy.js"),
        ]
        return components.url
    }

    /// Whether to hand off to StikDebug now. Not again within two minutes of the last
    /// hand-off, so a StikDebug that can't enable JIT doesn't bounce between the two apps.
    static func shouldHandOffToStikDebug(now: Date = Date()) -> Bool {
        guard isStikDebugHandOffEnabled else {
            return false
        }
        let last = UserDefaults.standard.double(forKey: stikDebugHandOffKey)
        return now.timeIntervalSince1970 - last > 120
    }

    static func recordStikDebugHandOff(now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: stikDebugHandOffKey)
    }
    #endif

    /// Bytes this process may still allocate, or 0 where the platform can't tell.
    static func currentAvailableMemory() -> UInt64 {
        #if os(iOS) || os(visionOS)
        return UInt64(os_proc_available_memory())
        #else
        return 0
        #endif
    }

    /// Free space on the volume that holds the VM library, or nil if unknown.
    static func availableStorageBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Windows images that are clearly not for ARM64. Insider and retail ARM images
    /// are named with "ARM64" or "arm64"; x64 images would boot only under slow x86
    /// emulation, which is not usable on iPad.
    static func looksLikeX64Image(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        guard !name.contains("arm64") && !name.contains("aarch64") else {
            return false
        }
        return name.contains("x64") || name.contains("amd64") || name.contains("x86")
    }
}
