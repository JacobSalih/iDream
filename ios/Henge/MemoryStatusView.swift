import SwiftUI

@MainActor
final class GuestMemoryMonitor: ObservableObject {
    static let shared = GuestMemoryMonitor()

    enum Pressure {
        case unknown, normal, warning, critical

        var text: String {
            switch self {
            case .unknown: return L10n.text("Not Reported")
            case .normal: return L10n.text("Normal")
            case .warning: return L10n.text("Elevated")
            case .critical: return L10n.text("Critical")
            }
        }
    }

    @Published private(set) var availableAppRAMMB = 0
    @Published private(set) var pressure = Pressure.unknown
    private let source: DispatchSourceMemoryPressure

    private init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.source.data
            self.pressure = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal
            self.refresh()
        }
        source.resume()
        refresh()
    }

    func refresh() {
        availableAppRAMMB = Int(henge_available_memory() >> 20)
    }
}

/// Unframed rows reused by configuration and session diagnostics.
struct MemoryStatusView: View {
    @Environment(\.locale) private var interfaceLocale
    let ramMB: Int
    @ObservedObject private var monitor = GuestMemoryMonitor.shared

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(L10n.text("Detected Physical RAM"), value: "\(GuestRAMBudget.text(Device.memoryBudget.physicalRAMMB)) (\(Device.memoryBudget.physicalRAMMB) MB)")
            LabeledContent(L10n.text("Session JIT Cache"), value: GuestRAMBudget.text(Device.memoryBudget.jitCacheMB))
            LabeledContent(L10n.text("Available App Memory Quota"), value: GuestRAMBudget.text(monitor.availableAppRAMMB))
            LabeledContent(L10n.text("System Memory Pressure"), value: monitor.pressure.text)
                .foregroundStyle(monitor.pressure == .warning || monitor.pressure == .critical ? Desk.bad : Desk.dim)
            if let notice = Device.memoryBudget.notice(for: ramMB) {
                Label(L10n.text(notice.text), systemImage: notice.isHighRisk ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(notice.isHighRisk ? Desk.bad : Desk.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.text("Available app quota is not total free device RAM. Increased memory entitlements and No Footprint do not add physical RAM; allocations show warnings only and are not strictly reserved."))
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
        .task {
            while !Task.isCancelled {
                monitor.refresh()
                do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                catch { break }
            }
        }
    }
}
