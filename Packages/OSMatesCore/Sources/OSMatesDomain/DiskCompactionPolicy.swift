public enum DiskCompactionPolicy {
    public static let defaultFragmentThreshold = 50_000

    public static func shouldAutoCompact(extentCount: Int, threshold: Int = defaultFragmentThreshold) -> Bool {
        extentCount >= threshold
    }
}
