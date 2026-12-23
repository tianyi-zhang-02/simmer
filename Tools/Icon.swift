import AppKit

func draw(_ pixels: Int, _ name: String) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h), xRadius:r, yRadius:r).fill()
    }
    func rgb(_ n:Int) -> NSColor {
        NSColor(srgbRed:CGFloat(n >> 16)/255,green:CGFloat(n >> 8 & 255)/255,blue:CGFloat(n & 255)/255,alpha:1)
    }
    let small = pixels <= 40
    func polygon(_ points:[(Int,Int)],_ fill:NSColor) {
        let path = NSBezierPath()
        for (i,p) in points.enumerated() {
            let point = NSPoint(x:p.0,y:p.1)
            if i == 0 { path.move(to:point) } else { path.line(to:point) }
        }
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = small ? 24 : 20
        fill.set()
        path.fill()
        path.stroke()
    }
    rect(92,92,840,840,200,rgb(0xE4E8EC))
    let navy = rgb(0x203B62)
    polygon([(241,631),(512,749),(783,631),(512,513)],navy)
    polygon([(241,499),(241,407),(512,287),(783,407),(783,499),(512,379)],rgb(0x467BCE))
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/Bench.iconset/"+name+".png"))
}
for size in [16,32,128,256,512] {
    try draw(size,"icon_\(size)x\(size)")
    try draw(size*2,"icon_\(size)x\(size)@2x")
}

func chunk(_ type: String, _ payload: Data) -> Data {
    let length = UInt32(payload.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: length) { Data($0) } + payload
}
var contents = Data()
for (size, standard, retina) in [(16,"icp4","ic11"),(32,"icp5","ic12"),(128,"ic07","ic13"),(256,"ic08","ic14"),(512,"ic09","ic10")] {
    for (tag, suffix) in [(standard,""),(retina,"@2x")] {
        let file = URL(fileURLWithPath: ".build/Bench.iconset/icon_\(size)x\(size)\(suffix).png")
        contents.append(chunk(tag, try Data(contentsOf: file)))
    }
}
try chunk("icns", contents).write(to: URL(fileURLWithPath: "Bench.app/Contents/Resources/BenchFlat.icns"))
