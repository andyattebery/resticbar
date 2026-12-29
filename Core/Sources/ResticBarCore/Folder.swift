import Foundation

/// Reads a folder with `getattrlistbulk`: one call for many of its files, with everything that `Sizes` asks of them. Asking for each
/// file by itself took eight times as long, most of it for `access`.
enum Folder {
    struct File {
        var folder: String
        var name: UnsafePointer<CChar>
        var id: UInt64
        var links: Int
        var used: Int
        var claimed: Int
        var isReadable: Bool
        var protection: Int?

        /// Made only when it is asked for: there are hundreds of thousands. Good until the next file.
        var path: String { folder + "/" + String(cString: name) }
    }

    /// Hands over each regular file, and returns the folders in it that are on this disk and on this Mac. nil: it can't be read.
    static func read(_ folder: String, disk: dev_t, _ file: (File) -> Void) -> [String]? {
        let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        // Another disk is mounted here.
        guard fstat(descriptor, &status) == 0, status.st_dev == disk else { return [] }

        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = common(ATTR_CMN_ERROR, ATTR_CMN_NAME, ATTR_CMN_OBJTYPE, ATTR_CMN_FLAGS, ATTR_CMN_USERACCESS, ATTR_CMN_FILEID, ATTR_CMN_DATA_PROTECT_FLAGS)
            | attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        wanted.fileattr = common(ATTR_FILE_LINKCOUNT, ATTR_FILE_ALLOCSIZE, ATTR_FILE_DATALENGTH)

        let size = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var folders: [String] = []
        while true {
            let count = getattrlistbulk(descriptor, &wanted, buffer, size, 0)
            guard count >= 0 else { return nil }
            guard count > 0 else { return folders }
            var item = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                var fields = Fields(at: item)
                item += fields.length
                let error = fields.next(ATTR_CMN_ERROR, as: UInt32.self) ?? 0
                guard let name = fields.name() else { continue }
                let kind = fields.next(ATTR_CMN_OBJTYPE, as: UInt32.self) ?? 0
                let flags = fields.next(ATTR_CMN_FLAGS, as: UInt32.self) ?? 0
                let access = fields.next(ATTR_CMN_USERACCESS, as: UInt32.self)
                let id = fields.next(ATTR_CMN_FILEID, as: UInt64.self) ?? 0
                let protection = fields.next(ATTR_CMN_DATA_PROTECT_FLAGS, as: UInt32.self)
                // Only its name is on this Mac.
                if flags & Sizes.dataless != 0 { continue }
                if kind == VDIR.rawValue {
                    folders.append(folder + "/" + String(cString: name))
                } else if kind == VREG.rawValue || error != 0 {
                    file(File(folder: folder, name: name, id: id, links: Int(fields.next(file: ATTR_FILE_LINKCOUNT, as: UInt32.self) ?? 1),
                              used: Int(fields.next(file: ATTR_FILE_ALLOCSIZE, as: Int64.self) ?? 0), claimed: Int(fields.next(file: ATTR_FILE_DATALENGTH, as: Int64.self) ?? 0),
                              isReadable: error == 0 && (access.map { $0 & UInt32(R_OK) != 0 } ?? true), protection: protection.map(Int.init)))
                }
            }
        }
    }

    private static func common(_ attributes: Int32...) -> attrgroup_t { attributes.reduce(0) { $0 | attrgroup_t(bitPattern: $1) } }

    /// The answer for one item: its length, which attributes are there, and then those, one after the other without a gap.
    private struct Fields {
        let length: Int
        private var at: UnsafeRawPointer
        private let there: attribute_set_t

        init(at item: UnsafeRawPointer) {
            length = Int(item.loadUnaligned(as: UInt32.self))
            there = item.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            at = item + 4 + MemoryLayout<attribute_set_t>.size
        }

        mutating func next<T: BitwiseCopyable>(_ attribute: Int32, as type: T.Type) -> T? {
            there.commonattr & attrgroup_t(bitPattern: attribute) == 0 ? nil : take(type)
        }

        mutating func next<T: BitwiseCopyable>(file attribute: Int32, as type: T.Type) -> T? {
            there.fileattr & attrgroup_t(bitPattern: attribute) == 0 ? nil : take(type)
        }

        /// It stands elsewhere: here is only how far from here.
        mutating func name() -> UnsafePointer<CChar>? {
            let here = at
            guard let place = next(ATTR_CMN_NAME, as: attrreference_t.self) else { return nil }
            return (here + Int(place.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
        }

        private mutating func take<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { at += MemoryLayout<T>.size }
            return at.loadUnaligned(as: type)
        }
    }
}
