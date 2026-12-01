import Darwin

/// Mach host clock in seconds. ScreenCaptureKit timestamps, Core Audio
/// AudioTimeStamp.mHostTime and CoreMIDI timestamps all share this clock,
/// which is what lets us line everything up.
public enum HostClock {
    private static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer, info.denom)
    }()

    public static func seconds(fromMachTime t: UInt64) -> Double {
        Double(t) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    public static func machTime(fromSeconds s: Double) -> UInt64 {
        UInt64(max(s, 0) * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer))
    }

    public static var now: Double { seconds(fromMachTime: mach_absolute_time()) }
}
