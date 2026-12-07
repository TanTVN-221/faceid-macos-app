enum ScanPurpose {
    case manual, enrollment, unlock
}

/// Uses camera presentation timestamps, so delayed delivery cannot turn duplicate
/// frames into additional evidence. The unlock cap accommodates jitter at 30 fps.
struct FramePacer {
    private let minimumInterval: Double
    private var lastAccepted = -Double.infinity

    init(purpose: ScanPurpose) {
        minimumInterval = purpose == .unlock ? 1.0 / 32 : 0.14
    }

    mutating func accept(_ timestamp: Double) -> Bool {
        guard timestamp.isFinite, timestamp - lastAccepted >= minimumInterval else { return false }
        lastAccepted = timestamp
        return true
    }
}
