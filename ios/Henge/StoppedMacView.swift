import SwiftUI

/// Terminal state after the engine has released the previous guest.
struct StoppedMacView: View {
    @Environment(\.locale) private var interfaceLocale
    let outcome: Int32
    let reason: String
    var start: (() -> Void)? = nil
    let close: () -> Void

    private var title: String {
        switch outcome {
        case Int32(HENGE_VM_OUTCOME_SHUTDOWN.rawValue): return L10n.text("Mac Shut Down")
        case Int32(HENGE_VM_OUTCOME_RESTART.rawValue): return L10n.text("Mac Requested Restart")
        case Int32(HENGE_VM_OUTCOME_HOST_STOP.rawValue): return L10n.text("Mac Stopped")
        case Int32(HENGE_VM_OUTCOME_STORAGE_ERROR.rawValue): return L10n.text("Disk Sync Failed")
        default: return L10n.text("Mac Stopped Unexpectedly")
        }
    }

    private var detail: String {
        let next = L10n.text("You can restart this Mac or return to the home screen.")
        switch outcome {
        case Int32(HENGE_VM_OUTCOME_SHUTDOWN.rawValue), Int32(HENGE_VM_OUTCOME_HOST_STOP.rawValue): return next
        case Int32(HENGE_VM_OUTCOME_RESTART.rawValue): return L10n.text("This Mac is ready to restart.")
        case Int32(HENGE_VM_OUTCOME_STORAGE_ERROR.rawValue):
            return L10n.text("Recent changes may not have been written to disk. Before restarting, make sure your storage device is connected and writable.")
        default: return L10n.format("Mac stopped: %@. ", String(describing: reason)) + next
        }
    }

    var body: some View {
        let _ = interfaceLocale
        VStack(spacing: 14) {
            Image(systemName: "power").font(.system(size: 30))
            Text(L10n.text(title)).font(.headline)
            Text(L10n.text(detail)).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            if let start { Button(L10n.text("Start Mac"), action: start).buttonStyle(.borderedProminent) }
            Button(L10n.text("Close"), action: close).buttonStyle(.bordered)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: 360)
        .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 22))
        .accessibilityIdentifier("stopped-mac")
    }
}
