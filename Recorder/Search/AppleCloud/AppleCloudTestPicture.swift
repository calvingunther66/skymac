import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// The picture that Test sends: drawn here, never one of the person's.
public enum AppleCloudTestPicture {
    public static func jpeg() -> Data? {
        guard let context = CGContext(
            data: nil, width: 1200, height: 760, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 760))
        context.setFillColor(CGColor(red: 0.18, green: 0.35, blue: 0.88, alpha: 1))
        context.fill(CGRect(x: 120, y: 180, width: 400, height: 400))
        let words = NSAttributedString(string: "Test picture", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 72, nil),
        ])
        context.textPosition = CGPoint(x: 600, y: 360)
        CTLineDraw(CTLineCreateWithAttributedString(words), context)
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
