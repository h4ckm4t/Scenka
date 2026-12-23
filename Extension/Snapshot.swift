import CoreImage
import CoreVideo
import Foundation
import IOSurface
import ObjectiveC
import os

/// Renders a still into an IOSurface wrapped for WallpaperAgent (used for the
/// lock screen and for transitions; without it they show grey).
enum SnapshotRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func payload(from image: CGImage, pixelSize: CGSize, fit: WallpaperItem.Fit) -> AnyObject? {
        let width = max(1, Int(pixelSize.width.rounded()))
        let height = max(1, Int(pixelSize.height.rounded()))
        let props: [IOSurfacePropertyKey: Any] = [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]
        guard let surface = IOSurface(properties: props),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        // Same placement as on screen: fill with the crop position, or the whole frame.
        let input = CIImage(cgImage: image)
        let w = CGFloat(width), h = CGFloat(height)
        let iw = input.extent.width, ih = input.extent.height
        var output: CIImage
        if fit.mode == "fitBlur" {
            let cover = max(w / iw, h / ih)
            let background = input.transformed(by: CGAffineTransform(scaleX: cover, y: cover))
                .clampedToExtent().applyingGaussianBlur(sigma: 40)
                .transformed(by: CGAffineTransform(translationX: (w - iw * cover) / 2, y: (h - ih * cover) / 2))
            let s = min(w / iw, h / ih)
            let front = input.transformed(by: CGAffineTransform(scaleX: s, y: s))
                .transformed(by: CGAffineTransform(translationX: (w - iw * s) / 2, y: (h - ih * s) / 2))
            output = front.composited(over: background)
        } else {
            let s = max(w / iw, h / ih)
            let x = (w - iw * s) * fit.anchorX
            let y = (h - ih * s) * (1 - fit.anchorY)
            output = input.transformed(by: CGAffineTransform(scaleX: s, y: s))
                .transformed(by: CGAffineTransform(translationX: x, y: y))
        }
        output = output.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))

        let destination = CIRenderDestination(ioSurface: surface)
        destination.colorSpace = space
        destination.isFlipped = true
        do {
            try context.startTask(toRender: output, from: output.extent, to: destination, at: .zero).waitUntilCompleted()
        } catch {
            extLog("Migawka: \(error)")
            return nil
        }
        if let list = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, list) }
        return createSnapshotXPC(surface: surface)
    }
}

/// Writes the snapshot's IOSurface into the XPC message ourselves.
///
/// Some macOS builds drop it when encoding WallpaperSnapshotXPC, and the agent
/// then has no picture for the lock screen. Technique from Aerial (MIT,
/// (c) Guillaume Louel): encode "surface" with NSXPCEncoder directly and keep
/// the system encoder as the fallback.
enum SnapshotEncoding {
    static func install() {
        guard let snapshotClass = objc_getClass("WallpaperSnapshotXPC") as? AnyClass,
              let method = class_getInstanceMethod(snapshotClass, NSSelectorFromString("encodeWithCoder:")),
              let coderClass = NSClassFromString("NSXPCCoder") else {
            extLog("Migawka: brak WallpaperSnapshotXPC.encodeWithCoder:")
            return
        }
        typealias Encode = @convention(c) (AnyObject, Selector, NSCoder) -> Void
        typealias EncodeXPC = @convention(c) (AnyObject, Selector, xpc_object_t, NSString) -> Void
        let selector = NSSelectorFromString("encodeWithCoder:")
        let original = unsafeBitCast(method_getImplementation(method), to: Encode.self)
        let offset = class_getInstanceVariable(snapshotClass, "rawValue").map(ivar_getOffset) ?? 8
        let encodeXPCSelector = NSSelectorFromString("encodeXPCObject:forKey:")

        let block: @convention(block) (AnyObject, NSCoder) -> Void = { object, coder in
            let pointer = Unmanaged.passUnretained(object).toOpaque()
                .load(fromByteOffset: offset, as: UnsafeRawPointer?.self)
            guard coder.isKind(of: coderClass), let pointer,
                  let implementation = class_getMethodImplementation(object_getClass(coder), encodeXPCSelector) else {
                original(object, selector, coder)
                return
            }
            let surface = Unmanaged<IOSurface>.fromOpaque(pointer).takeUnretainedValue()
            unsafeBitCast(implementation, to: EncodeXPC.self)(coder, encodeXPCSelector, IOSurfaceCreateXPCObject(surface), "surface")
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}
