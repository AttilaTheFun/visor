// A made-up ext4 image for the read-only-disk tests: a file whose superblock
// (1024 bytes at offset 1024) carries just the few fields ReadOnlyDiskFile
// reads — the magic, the block size, the block count and the incompat feature
// flags — so a test can make a sound image, or one that is not ext4, wasn't
// closed cleanly, or is cut short, without a real mkfs. Nothing here is a real
// filesystem; it's only enough bytes for the cheap superblock check.

import Foundation

enum ExtFourImage {
    /// Bytes for a file of `fileBytes` with the given superblock fields. A
    /// sound image has `blocks * (1024 << logBlockSize) == fileBytes`.
    static func data(fileBytes: Int, magic: UInt16 = 0xEF53, logBlockSize: UInt32 = 0,
                     blocks: UInt64 = 0, incompat: UInt32 = 0) -> Data {
        var data = Data(count: max(fileBytes, 0))
        func put16(_ value: UInt16, at offset: Int) {
            data[offset] = UInt8(value & 0xff)
            data[offset + 1] = UInt8((value >> 8) & 0xff)
        }
        func put32(_ value: UInt32, at offset: Int) {
            for i in 0..<4 { data[offset + i] = UInt8((value >> (8 * i)) & 0xff) }
        }
        if data.count >= 2048 {
            put32(UInt32(truncatingIfNeeded: blocks), at: 1024 + 0x4)    // s_blocks_count_lo
            put32(logBlockSize, at: 1024 + 0x18)                          // s_log_block_size
            put16(magic, at: 1024 + 0x38)                                 // s_magic
            put32(incompat, at: 1024 + 0x60)                              // s_feature_incompat
            if incompat & 0x80 != 0 { put32(UInt32(truncatingIfNeeded: blocks >> 32), at: 1024 + 0x150) }  // s_blocks_count_hi
        }
        return data
    }

    /// A sound image of `fileBytes` (1 KiB blocks filling the file).
    static func sound(fileBytes: Int = 4096) -> Data {
        data(fileBytes: fileBytes, blocks: UInt64(fileBytes / 1024))
    }
}
