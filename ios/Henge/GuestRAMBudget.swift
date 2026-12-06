import Foundation

/// Memory advice only. Valid configurations are never capped by the host's RAM.
struct GuestRAMBudget {
    static let portableRAMRange = 1024...16384
    static let stepMB = 512

    struct Notice: Equatable {
        let text: String
        let isHighRisk: Bool
    }

    let physicalRAMMB: Int
    let jitCacheMB: Int

    init(physicalMemoryBytes: UInt64, jitCacheMB: Int) {
        physicalRAMMB = Int(physicalMemoryBytes >> 20)
        self.jitCacheMB = max(0, min(jitCacheMB, Self.portableRAMRange.upperBound))
    }

    static func isValidPortableRAMMB(_ ramMB: Int) -> Bool {
        portableRAMRange.contains(ramMB)
    }

    var allPhysicalRAMMB: Int {
        min(max(Self.portableRAMRange.lowerBound, physicalRAMMB), Self.portableRAMRange.upperBound)
    }

    var estimatedJITFootprintMB: Int {
        jitCacheMB + jitCacheMB * 3 / 4
    }

    func notice(for ramMB: Int) -> Notice? {
        guard Self.isValidPortableRAMMB(ramMB) else {
            return Notice(text: L10n.text("Invalid memory setting; currently 1–16 GB is supported."), isHighRisk: true)
        }
        if ramMB >= physicalRAMMB {
            return Notice(
                text: L10n.text("All or more than physical RAM is allocated. iPadOS, iDream, and the GPU still need memory, which may cause out-of-memory crashes, app termination, or unsaved data loss; this configuration can still boot."),
                isHighRisk: true
            )
        }
        let remaining = physicalRAMMB - ramMB
        // This threshold informs the warning, not allocation or boot eligibility.
        if remaining < max(2048, physicalRAMMB / 4) + estimatedJITFootprintMB + 512 {
            return Notice(
                text: L10n.format("About %@ of physical RAM remains, which must still cover iPadOS, JIT, iDream, and the GPU. Heavy workloads may exhaust memory; this configuration can still boot.", String(describing: Self.text(remaining))),
                isHighRisk: true
            )
        }
        if ramMB < 4096 {
            return Notice(text: L10n.text("Allocating less than 4 GB to macOS increases swap usage and may reduce performance."), isHighRisk: false)
        }
        return nil
    }

    static func text(_ ramMB: Int) -> String {
        if ramMB < 1024 { return "\(max(0, ramMB)) MB" }
        if ramMB % 1024 == 0 { return "\(ramMB / 1024) GB" }
        if ramMB % 512 == 0 { return String(format: "%.1f GB", Double(ramMB) / 1024) }
        return String(format: "%.2f GB", Double(ramMB) / 1024)
    }
}
