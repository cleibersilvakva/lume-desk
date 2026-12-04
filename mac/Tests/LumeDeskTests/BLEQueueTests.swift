import Foundation
import Testing
@testable import LumeDesk

@Suite("BLE Write Queue Tests")
struct BLEQueueTests {

    @Test("Priority lines always preempt bulk cover chunks without interleaving in-flight line")
    func priorityPreemptsBulkAndNeverInterleaves() {
        var q = BLEWriteQueue()

        let cover1 = LineCodec.encode("A\t0123456789\t0\t" + String(repeating: "X", count: 60))
        q.enqueue(cover1)

        // Start sending cover1 in 20-byte chunks
        let firstFrag = q.peekNextChunk(maxChunkSize: 20)
        #expect(firstFrag?.count == 20)

        // Enqueue a priority stats line while cover1 is mid-flight
        let statsLine = LineCodec.encode("S\t12\t48\t63")
        q.enqueue(statsLine)

        // Remaining chunks of cover1 must finish first (never interleaved)
        var reassembled = Data()
        while let frag = q.peekNextChunk(maxChunkSize: 20) {
            reassembled.append(frag)
            q.popCurrentChunk()
            if reassembled.count == cover1.count {
                break
            }
        }
        #expect(reassembled == cover1)

        // Next chunk must be the priority stats line
        let next = q.peekNextChunk(maxChunkSize: 20)
        #expect(next == statsLine)
        q.popCurrentChunk()
        #expect(!q.hasPending)
    }

    @Test("Switching cover ID drops stale cover chunks from bulk queue")
    func newCoverIDClearsOldBulk() {
        var q = BLEWriteQueue()
        q.enqueue(LineCodec.encode("A\taaaaaaaaaa\t0\tAAA"))
        q.enqueue(LineCodec.encode("A\taaaaaaaaaa\t600\tBBB"))
        #expect(q.bulkCount == 2)

        q.enqueue(LineCodec.encode("A\tbbbbbbbbbb\t0\tCCC"))
        #expect(q.bulkCount == 1)

        let chunk = q.peekNextChunk(maxChunkSize: 100)
        #expect(chunk == LineCodec.encode("A\tbbbbbbbbbb\t0\tCCC"))
    }

    @Test("Priority queue caps at 200 items dropping oldest")
    func priorityQueueCapsAt200() {
        var q = BLEWriteQueue()
        for i in 0..<250 {
            q.enqueue(LineCodec.encode("S\t\(i % 100)\t50\t50"))
        }
        #expect(q.priorityCount == 200)
        // Oldest remaining should be i = 50
        let first = q.peekNextChunk(maxChunkSize: 100)
        #expect(first == LineCodec.encode("S\t50\t50\t50"))
    }
}
