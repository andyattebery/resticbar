import Foundation

/// Takes the helper's lines of one search where they come, off the main thread, and says when the window is told. It is told of
/// the first result at once, and then again after a pause as long as something came: a telling sorts the results that show. What came last is told too, without another line after it, and nothing of it is lost at a stop.
public final class SearchFeed {
    private let lock = NSLock()
    private let disk: DiskLook
    private let home: String
    private var search: BackupSearch
    private var hasNews = false
    /// The window is being told, or will be after the pause.
    private var isTelling = false
    private var isOver = false

    public init(_ search: BackupSearch, disk: DiskLook) {
        self.search = search
        home = search.home
        self.disk = disk
    }

    /// True when a telling has to begin: with `news`, and with `news` again after each `pause` until there is none.
    public func take(_ line: HelperLine) -> Bool {
        // The look at the Mac for what is new comes before the lock. A disk that sleeps takes seconds, and a stop waits for the lock.
        let item = lock.withLock { !isOver && search.isNew(line) } ? FolderItem.found(line, home: home, disk: disk) : nil
        return lock.withLock {
            guard !isOver else { return false }
            search.take(line, item: item)
            hasNews = true
            defer { isTelling = true }
            return !isTelling
        }
    }

    /// The search as it is now, if anything came since the last time. If nothing did, the telling ends, and the next line begins
    /// another.
    public func news() -> BackupSearch? {
        lock.withLock {
            guard hasNews, !isOver else {
                isTelling = false
                return nil
            }
            hasNews = false
            return search
        }
    }

    public var pause: TimeInterval { lock.withLock { search.items.count < 2000 ? 0.25 : 1 } }

    /// The helper has ended: the search with everything that came, to be told at once. nil after a stop, which was told.
    public func ended(_ answer: HelperAnswer) -> BackupSearch? {
        lock.withLock {
            guard !isOver else { return nil }
            isOver = true
            search.ended(answer)
            return search
        }
    }

    /// The window stops it: the search with everything that came, to be told at once. No line counts after it. One that had just
    /// gone to its end by itself stays ended.
    public func stop() -> BackupSearch {
        lock.withLock {
            isOver = true
            search.stop()
            return search
        }
    }
}
