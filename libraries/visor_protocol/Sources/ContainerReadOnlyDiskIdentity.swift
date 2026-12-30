/// A read-only disk file's size, inode and ctime in nanoseconds, from one
/// `stat`: what's kept of it to tell a changed file at a start without reading
/// the whole thing again. ctime moves when the inode changes and can't be set
/// back the way the modification time can; it's compared exactly.
public struct ContainerReadOnlyDiskIdentity: Equatable, Sendable {
    public var size: UInt64
    public var inode: UInt64
    public var ctimeNanos: Int64

    public init(size: UInt64, inode: UInt64, ctimeNanos: Int64) {
        self.size = size
        self.inode = inode
        self.ctimeNanos = ctimeNanos
    }
}
