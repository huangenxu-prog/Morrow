import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Production rendering of the approved green PChat icon:
// preserve the chat bubble and slanted P silhouette, remove presentation
// shadow/white margins, and let iOS apply the actual icon mask.
let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                    bytesPerRow: size * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
    CGColor(red: r/255, green: g/255, blue: b/255, alpha: 1)
}
let isTestCopy = ProcessInfo.processInfo.environment["PCHAT_TEST_COPY"] == "1"
let colors = isTestCopy
    ? [color(176,140,224), color(139,100,196), color(105,68,165)]
    : [color(51,225,100), color(12,196,76), color(2,161,65)]
let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0,0.48,1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x:512,y:0), end: CGPoint(x:512,y:1024), options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
let path = CGMutablePath()
func m(_ x: CGFloat,_ y: CGFloat) { path.move(to: CGPoint(x:x,y:y)) }
func l(_ x: CGFloat,_ y: CGFloat) { path.addLine(to: CGPoint(x:x,y:y)) }
func c(_ x1: CGFloat,_ y1: CGFloat,_ x2: CGFloat,_ y2: CGFloat,_ x: CGFloat,_ y: CGFloat) {
    path.addCurve(to: CGPoint(x:x,y:y), control1: CGPoint(x:x1,y:y1), control2: CGPoint(x:x2,y:y2))
}
// Bubble outer contour and tail, traced from the approved artwork.
m(516,155)
c(711,154,870,309,870,510)
c(870,707,714,866,516,867)
c(451,867,389,848,336,812)
l(205,854)
c(180,863,159,848,165,823)
l(208,672)
c(179,620,164,565,164,510)
c(164,310,322,155,516,155)
path.closeSubpath()
// Bubble interior, including the open tail.
m(516,217)
c(678,217,808,348,808,511)
c(808,674,678,806,516,806)
c(453,806,397,787,351,752)
c(344,747,337,747,326,751)
l(240,778)
l(270,677)
c(273,669,271,662,266,654)
c(237,609,223,562,223,510)
c(223,348,354,217,516,217)
path.closeSubpath()
// Slanted white P and its counter.
m(456,349)
l(577,349)
c(646,349,690,385,690,449)
c(690,536,631,595,546,595)
l(463,595)
l(456,640)
c(450,668,433,683,408,683)
c(383,683,365,665,369,636)
l(405,403)
c(410,369,427,349,456,349)
path.closeSubpath()
m(488,415)
l(557,415)
c(586,415,604,433,604,457)
c(604,494,580,521,544,521)
l(471,521)
l(488,415)
path.closeSubpath()
ctx.setFillColor(color(255,255,255))
ctx.addPath(path)
ctx.fillPath(using:.evenOdd)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("PNG write failed") }
