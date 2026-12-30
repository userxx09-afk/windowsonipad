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

import SwiftUI
import UniformTypeIdentifiers

/// Single screen that takes a Windows 11 ARM64 ISO and goes straight to a running installer.
struct WindowsQuickSetupView: View {
    @EnvironmentObject private var data: UTMData
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var imageURL: URL?
    @State private var isImporterPresented = false
    @State private var warning: String?

    private static let jitHelpURL = URL(string: "https://docs.getutm.app/installation/ios/")!
    private static let windowsDownloadURL = URL(string: "https://www.microsoft.com/software-download/windows11arm64")!

    var isJitAvailable: Bool {
        #if WITH_JIT
        Main.jitAvailable
        #else
        true
        #endif
    }

    var hasEnoughMemory: Bool {
        WindowsQuickSetup.hasEnoughMemory(availableMemory: WindowsQuickSetup.currentAvailableMemory())
    }

    /// Shown under the memory row so testers can report the real numbers.
    var memoryDetail: String {
        let gib = 1_073_741_824.0
        let available = Double(WindowsQuickSetup.currentAvailableMemory()) / gib
        let physical = Double(ProcessInfo.processInfo.physicalMemory) / gib
        var guestMib = WindowsQuickSetup.recommendedMemoryMib(physicalMemory: ProcessInfo.processInfo.physicalMemory, availableMemory: WindowsQuickSetup.currentAvailableMemory())
        #if os(iOS) || os(visionOS)
        guestMib = min(guestMib, WindowsQuickSetup.maximumMemoryMibOnIPad)
        #endif
        let guest = Double(guestMib) / 1024
        return String(format: NSLocalizedString("Available to WinPad: %.1f GB of %.0f GB. Windows will get %.0f GB.", comment: "WindowsQuickSetupView"), available, physical, guest)
    }

    var hasEnoughStorage: Bool {
        guard let free = WindowsQuickSetup.availableStorageBytes(at: UTMData.defaultStorageUrl) else {
            return true
        }
        return free >= WindowsQuickSetup.recommendedFreeSpaceBytes
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    StatusRow(ok: isJitAvailable,
                              okText: "Fast mode (JIT) is on",
                              problemText: "Fast mode (JIT) is off. Windows will be too slow to use until you enable JIT, for example with StikDebug or AltStore.")
                    if !isJitAvailable {
                        Button("How to enable JIT") {
                            openURL(Self.jitHelpURL)
                        }
                    }
                    StatusRow(ok: hasEnoughMemory,
                              okText: "Enough memory for Windows",
                              problemText: "iPadOS is limiting WinPad's memory, so Windows will get only 2 GB and run slowly. Sideloadly doesn't apply the increased memory limit. Install WinPad with Impactor instead to unlock it.",
                              detail: memoryDetail)
                    StatusRow(ok: hasEnoughStorage,
                              okText: "Enough free storage",
                              problemText: "Free up at least 32 GB on this iPad before installing Windows.")
                } header: {
                    Text("This iPad")
                }

                Section {
                    Button {
                        isImporterPresented = true
                    } label: {
                        Label(imageURL?.lastPathComponent ?? "Choose Windows 11 ARM64 ISO…", systemImage: "opticaldisc")
                    }
                    Button("Get Windows 11 for ARM from Microsoft") {
                        openURL(Self.windowsDownloadURL)
                    }
                    if let warning {
                        Text(warning).font(.footnote).foregroundColor(.orange)
                    }
                } header: {
                    Text("Windows installer")
                } footer: {
                    Text("You need your own Windows 11 ARM64 installer and licence. Windows is not included with this app.")
                }

                Section {
                    Button {
                        startSetup()
                    } label: {
                        HStack {
                            Spacer()
                            Label("Set up Windows 11", systemImage: "play.fill").font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(imageURL == nil || data.busy)
                } footer: {
                    Text("Creates the virtual machine with settings tuned for this iPad, adds the Windows drivers, and starts the installer.")
                }
            }
            .navigationTitle("Set up Windows")
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $isImporterPresented, allowedContentTypes: [.data], onCompletion: selectImage)
    }

    private func selectImage(_ result: Result<URL, Error>) {
        guard let url = try? result.get() else {
            return
        }
        imageURL = url
        if WindowsQuickSetup.looksLikeX64Image(url) {
            warning = NSLocalizedString("This looks like an x64 installer. Use the ARM64 version of Windows 11; x64 Windows is far too slow to emulate on iPad.", comment: "WindowsQuickSetupView")
        } else if url.pathExtension.lowercased() != "iso" {
            warning = NSLocalizedString("Expected an .iso file. Other formats may not boot.", comment: "WindowsQuickSetupView")
        } else {
            warning = nil
        }
    }

    private func startSetup() {
        guard let imageURL else {
            return
        }
        dismiss()
        data.busyWorkAsync {
            let config = try await MainActor.run { () throws -> UTMQemuConfiguration in
                let state = VMWizardState()
                WindowsQuickSetup.configure(state, bootImageURL: imageURL, name: uniqueName())
                guard let config = try state.generateConfig() as? UTMQemuConfiguration else {
                    throw NSLocalizedString("Invalid configuration type.", comment: "WindowsQuickSetupView")
                }
                WindowsQuickSetup.tune(config)
                return config
            }
            let vm = try await data.create(config: config)
            if let wrapped = await vm.wrapped {
                // drivers and the unattend file that skips the TPM/RAM checks and the online account
                try await data.mountSupportTools(for: wrapped)
            }
            await MainActor.run {
                data.run(vm: vm)
            }
        }
    }

    @MainActor
    private func uniqueName() -> String {
        let existing = Set(data.virtualMachines.compactMap { $0.config?.information.name })
        var name = WindowsQuickSetup.defaultName
        var index = 2
        while existing.contains(name) {
            name = "\(WindowsQuickSetup.defaultName) (\(index))"
            index += 1
        }
        return name
    }
}

private struct StatusRow: View {
    let ok: Bool
    let okText: LocalizedStringKey
    let problemText: LocalizedStringKey
    var detail: String? = nil

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(ok ? okText : problemText)
                if let detail {
                    Text(detail).font(.caption).foregroundColor(.secondary)
                }
            }
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(ok ? .green : .orange)
        }
    }
}

struct WindowsQuickSetupView_Previews: PreviewProvider {
    static var previews: some View {
        WindowsQuickSetupView()
    }
}
