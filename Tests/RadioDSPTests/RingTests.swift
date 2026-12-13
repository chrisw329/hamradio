// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import Foundation
import RadioDSP

private func write(_ r: OpaquePointer, _ v: [Float]) -> Int {
    Int(v.withUnsafeBufferPointer { rdsp_ring_write(r, $0.baseAddress, Int32(v.count)) })
}
private func read(_ r: OpaquePointer, _ n: Int) -> [Float] {
    var out = [Float](repeating: -1, count: n)
    let got = Int(out.withUnsafeMutableBufferPointer { rdsp_ring_read(r, $0.baseAddress, Int32(n)) })
    return Array(out[0..<got])
}

private final class Box: @unchecked Sendable {
    let ring: OpaquePointer
    init(_ r: OpaquePointer) { ring = r }
    nonisolated(unsafe) var failure: String?
}

@Suite struct RingTests {
    @Test func wrapsAround() {
        let r = rdsp_ring_create(8)!
        defer { rdsp_ring_destroy(r) }
        var next: Float = 0
        var expect: Float = 0
        for _ in 0..<20 {
            let chunk = (0..<5).map { _ in defer { next += 1 }; return next }
            #expect(write(r, chunk) == 5)
            for v in read(r, 5) { #expect(v == expect); expect += 1 }
        }
        #expect(rdsp_ring_fill(r) == 0)
    }

    @Test func shortWriteWhenFull() {
        let r = rdsp_ring_create(10)!   // rounds up to 16
        defer { rdsp_ring_destroy(r) }
        #expect(write(r, [Float](repeating: 1, count: 20)) == 16)
        #expect(rdsp_ring_fill(r) == 16)
        #expect(write(r, [2]) == 0)
        #expect(read(r, 3).count == 3)
        #expect(write(r, [3, 3, 3, 3, 3]) == 3)
    }

    @Test func shortReadWhenEmpty() {
        let r = rdsp_ring_create(8)!
        defer { rdsp_ring_destroy(r) }
        #expect(read(r, 4).isEmpty)
        _ = write(r, [1, 2, 3])
        #expect(read(r, 10) == [1, 2, 3])
        #expect(read(r, 1).isEmpty)
        #expect(rdsp_ring_create(0) == nil)
        #expect(rdsp_ring_create(-5) == nil)
    }

    @Test func dropDiscardsOldest() {
        let r = rdsp_ring_create(8)!
        defer { rdsp_ring_destroy(r) }
        _ = write(r, [1, 2, 3, 4, 5])
        rdsp_ring_drop(r, 2)
        #expect(rdsp_ring_fill(r) == 3)
        #expect(read(r, 10) == [3, 4, 5])
        _ = write(r, [9])
        rdsp_ring_drop(r, 100)
        #expect(rdsp_ring_fill(r) == 0)
    }

    @Test func survivesTwoThreads() {
        let total = 4_800_000, chunk = 480  // values 0...4_799_999
        let box = Box(rdsp_ring_create(4096)!)
        defer { rdsp_ring_destroy(box.ring) }
        let done = DispatchSemaphore(value: 0)
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
        let ring = box.ring
        let writer = Thread {
            var buf = [Float](repeating: 0, count: chunk)
            var sent = 0
            while sent < total {
                if DispatchTime.now().uptimeNanoseconds > deadlineNs { return }
                for i in 0..<chunk { buf[i] = Float(sent + i) }
                var off = 0
                while off < chunk {
                    if DispatchTime.now().uptimeNanoseconds > deadlineNs { return }
                    let n = buf.withUnsafeBufferPointer { rdsp_ring_write(ring, $0.baseAddress! + off, Int32(chunk - off)) }
                    off += Int(n)
                    if n == 0 { sched_yield() }
                }
                sent += chunk
            }
        }
        let reader = Thread {
            var buf = [Float](repeating: 0, count: 700)
            var expect = 0
            while expect < total {
                if DispatchTime.now().uptimeNanoseconds > deadlineNs {
                    box.failure = "timeout at \(expect)"; break
                }
                let n = Int(buf.withUnsafeMutableBufferPointer { rdsp_ring_read(ring, $0.baseAddress, 700) })
                if n == 0 { sched_yield(); continue }
                for i in 0..<n {
                    if buf[i] != Float(expect + i) { box.failure = "expected \(expect + i) got \(buf[i])"; break }
                }
                if box.failure != nil { break }
                expect += n
            }
            done.signal()
        }
        writer.start(); reader.start()
        let r = done.wait(timeout: .now() + 15)
        #expect(r == .success)
        #expect(box.failure == nil)
    }
}
