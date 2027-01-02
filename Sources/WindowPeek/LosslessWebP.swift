import Foundation
import CoreGraphics

// ImageIO 在部分系统只提供 WebP 解码。用 VP8L 的字面量模式写入无损图像，无需外部命令。
enum LosslessWebP {
    private struct Bits {
        var data = Data()
        private var bits: UInt32 = 0
        private var used = 0
        mutating func put(_ value: Int, _ n: Int) {
            bits |= UInt32(value) << used
            used += n
            while used >= 8 {
                data.append(UInt8(truncatingIfNeeded:bits))
                used -= 8
                bits >>= 8
            }
        }
        mutating func fixed(green: Bool = false) {
            // 码长表只需要 0 和 8。绿通道额外的 24 个长度符号不用。
            put(0,1); put(8,4)
            for i in 0..<12 { put(i == 2 || i == 11 ? 1 : 0,3) }
            put(0,1)
            for _ in 0..<32 { put(255,8) }
            if green { put(0,24) }
        }
        mutating func one(_ value: Int) {
            put(1,1); put(0,1); put(1,1); put(value,8)
        }
        mutating func finish() -> Data {
            if used > 0 { put(0,8-used) }
            return data
        }
    }
    private static let reverse = (0..<256).map { x in
        (0..<8).reduce(UInt8(0)) { ($0 << 1) | UInt8((x >> $1) & 1) }
    }
    static func encode(_ image: CGImage) throws -> Data {
        let w = image.width, h = image.height
        guard w <= 16384, h <= 16384,
              let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = ctx.data?.assumingMemoryBound(to:UInt8.self) else { throw ToolProblem("无法编码 WebP。") }
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        defer { withExtendedLifetime(ctx) {} }
        let alpha = stride(from:3,to:4*w*h,by:4).contains { pixels[$0] != 255 }
        var b = Bits()
        b.data.reserveCapacity(w*h*(alpha ? 4 : 3)+256)
        b.put(0x2f,8); b.put(w-1,14); b.put(h-1,14); b.put(alpha ? 1 : 0,1)
        b.put(0,6) // 版本、变换、颜色缓存和分区编码
        b.fixed(green:true); b.fixed(); b.fixed()
        if alpha { b.fixed() } else { b.one(255) }
        b.one(0)
        for i in stride(from:0,to:4*w*h,by:4) {
            let a = Int(pixels[i+3])
            func raw(_ channel: Int) -> Int {
                let v = Int(pixels[i+channel])
                return a == 255 || a == 0 ? v : min(255,(v*255+a/2)/a)
            }
            b.put(Int(reverse[raw(1)]),8); b.put(Int(reverse[raw(0)]),8); b.put(Int(reverse[raw(2)]),8)
            if alpha { b.put(Int(reverse[a]),8) }
        }
        let chunk = b.finish()
        func le(_ n:Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8)
        data += le(12+chunk.count+chunk.count%2)
        data += Data("WEBPVP8L".utf8)
        data += le(chunk.count)
        data += chunk
        if chunk.count % 2 != 0 { data.append(0) }
        return data
    }
}
