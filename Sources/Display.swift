import Foundation
import IOKit
import CoreGraphics

/// Brightness of external monitors over DDC/CI (VCP code 0x10), through the private IOAVService calls Apple Silicon Macs use.
/// Private API: if a macOS update removes it, the feature simply reports "not available".
enum ExternalDisplay {
    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias ReadFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias WriteFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn

    private static let fns: (CreateFn, ReadFn, WriteFn)? = {
        let h = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(h, "IOAVServiceCreateWithService"), let r = dlsym(h, "IOAVServiceReadI2C"), let w = dlsym(h, "IOAVServiceWriteI2C") else { return nil }
        return (unsafeBitCast(c, to: CreateFn.self), unsafeBitCast(r, to: ReadFn.self), unsafeBitCast(w, to: WriteFn.self))
    }()

    /// One handle per connected external monitor.
    static func services() -> [CFTypeRef] {
        guard let f = fns else { return [] }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [CFTypeRef] = []
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            let loc = IORegistryEntryCreateCFProperty(svc, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if loc == "External", let av = f.0(kCFAllocatorDefault, svc)?.takeRetainedValue() { out.append(av) }
        }
        return out
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt8 { bytes.reduce(UInt8(0x6E ^ 0x51), ^) }   // read requests only

    /// Current and maximum value of a continuous or simple VCP feature, or nil when the monitor does not answer.
    static func readVCP(_ av: CFTypeRef, code: UInt8) -> (current: Int, max: Int)? {
        guard let f = fns else { return nil }
        var req: [UInt8] = [0x82, 0x01, code]
        req.append(checksum(req))
        guard f.2(av, 0x37, 0x51, req, UInt32(req.count)) == KERN_SUCCESS else { return nil }
        usleep(50_000)
        var buf = [UInt8](repeating: 0, count: 12)
        guard f.1(av, 0x37, 0x51, &buf, 12) == KERN_SUCCESS, buf[2] == 0x02, buf[3] == 0, buf[4] == code else { return nil }
        let maxV = Int(buf[6]) << 8 | Int(buf[7]), cur = Int(buf[8]) << 8 | Int(buf[9])
        return (cur, maxV)
    }

    /// DDC/CI capabilities string (opcode 0xF3), read in fragments of up to 32 bytes. nil when the monitor does not answer.
    static func capabilities(_ av: CFTypeRef) -> String? {
        guard let f = fns else { return nil }
        var out: [UInt8] = []
        var offset = 0
        while offset < 2048 {
            var req: [UInt8] = [0x83, 0xF3, UInt8(offset >> 8), UInt8(offset & 0xFF)]
            req.append(checksum(req))
            var chunk: [UInt8]?
            for _ in 0..<3 {                                   // a busy monitor sometimes drops a fragment: retry
                guard f.2(av, 0x37, 0x51, req, UInt32(req.count)) == KERN_SUCCESS else { continue }
                usleep(60_000)
                var buf = [UInt8](repeating: 0, count: 40)
                guard f.1(av, 0x37, 0x51, &buf, 40) == KERN_SUCCESS, buf[1] & 0x80 != 0, buf[2] == 0xE3 else { continue }
                let len = Int(buf[1] & 0x7F)
                guard len >= 3, len + 2 <= buf.count, Int(buf[3]) << 8 | Int(buf[4]) == offset else { continue }
                chunk = Array(buf[5..<(len + 2)])
                break
            }
            guard let c = chunk else { return out.isEmpty ? nil : String(decoding: out.prefix { $0 != 0 }, as: UTF8.self) }
            if c.isEmpty { break }
            out += c
            offset += c.count
        }
        return out.isEmpty ? nil : String(decoding: out.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Current and maximum brightness, or nil when the monitor does not answer.
    static func read(_ av: CFTypeRef) -> (current: Int, max: Int)? {
        readVCP(av, code: 0x10).flatMap { $0.max > 0 ? $0 : nil }
    }

    @discardableResult
    static func write(_ av: CFTypeRef, value: Int) -> Bool {
        guard let f = fns else { return false }
        let pkt = ddcSetPacket(code: 0x10, value: UInt16(max(0, min(value, 0xFFFF))))
        return f.2(av, 0x37, 0x51, pkt, UInt32(pkt.count)) == KERN_SUCCESS
    }

    /// LG ignores the standard input select (VCP 0x60). Its vendor command 0xF4 (0x90 = HDMI 1, 0x91 = HDMI 2, see `lgInputValue`), sent from
    /// sub-address 0x50, works on the LG WK95U. The monitor may only hear the Mac while the Mac's own input is active.
    @discardableResult
    static func switchLG(_ av: CFTypeRef, value: UInt16) -> Bool {
        guard let f = fns else { return false }
        let pkt = ddcSetPacket(code: 0xF4, value: value, source: 0x50)
        return f.2(av, 0x37, 0x50, pkt, UInt32(pkt.count)) == KERN_SUCCESS
    }

    /// True if an external display made by LG (EDID vendor "GSM") is connected.
    static func hasLG() -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return false }
        return ids.prefix(Int(n)).contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) == 0x1E6D }
    }
}
