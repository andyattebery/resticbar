import Foundation

public enum FileProtection {
    /// The data protection class of a regular file, read without opening it: macOS gives it also for a file that
    /// can't be opened. nil for anything but a regular file, and when macOS doesn't say.
    public static func protectionClass(ofFileAt path: String) -> Int? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_DATA_PROTECT_FLAGS)
        // What comes back: the length of it all, then the one attribute that was asked for.
        var answer = [UInt32](repeating: 0, count: 4)
        let size = answer.count * MemoryLayout<UInt32>.size
        let result = answer.withUnsafeMutableBytes { getattrlist(path, &list, $0.baseAddress, size, UInt32(FSOPT_NOFOLLOW)) }
        guard result == 0, answer[0] >= 8 else { return nil }
        return Int(answer[1])
    }
}
