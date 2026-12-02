import CoreGraphics
import CoreVideo
import Foundation
import IOSurface

/// Keeps the display surfaces a framebuffer is presented from.
///
/// A presented frame is a whole surface that the system reads at its own
/// pace, so the frame after it needs a different one. A surface comes back
/// from the pool a few frames later, still holding what it last showed, and
/// only what has changed since then is copied into it. A caret that blinks on
/// a large desktop then moves a few hundred bytes, where a snapshot of the
/// framebuffer would move all of it for every frame.
///
/// Not thread-safe: use it from the queue that writes the framebuffer.
public final class FramebufferSurfaceStore {
    /// How many frames of damage are remembered. A surface that has been
    /// away for longer than this is copied whole.
    static let historyLimit = 8

    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0
    private var poolOrigin = (x: 0, y: 0)
    private var generation: UInt64 = 0
    /// What each recent frame changed, oldest first.
    private var history: [(generation: UInt64, damage: FramebufferDamage)] = []
    /// The frame each surface was last brought up to date for.
    private var surfaceGenerations: [IOSurfaceID: UInt64] = [:]
    private let colorSpace: CGColorSpace?

    /// Pixels copied for the most recent frame, for statistics and tests.
    public private(set) var lastCopiedPixelCount = 0

    /// - Parameter colorSpace: What the framebuffer's values mean. RFB does
    ///   not say, and sRGB is what servers assume.
    public init(colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB)) {
        self.colorSpace = colorSpace
    }

    /// Forget every surface. The next frame is copied whole.
    public func reset() {
        pool = nil
        poolWidth = 0
        poolHeight = 0
        poolOrigin = (0, 0)
        history.removeAll(keepingCapacity: true)
        surfaceGenerations.removeAll(keepingCapacity: true)
    }

    /// A surface holding the framebuffer as it is now.
    ///
    /// - Parameters:
    ///   - damage: Everything written to the framebuffer since the previous
    ///     call.
    ///   - region: The part of the framebuffer to show, for one display of
    ///     several. Nil shows all of it.
    /// - Returns: Nil when no surface could be made, or the framebuffer's
    ///   pixels cannot be presented this way.
    public func makeFrame(
        from framebuffer: Framebuffer,
        damage: FramebufferDamage,
        region: FramebufferDamage.Rect? = nil
    ) -> CVPixelBuffer? {
        let size = framebuffer.size
        let whole = FramebufferDamage.Rect(
            x: 0, y: 0, width: Int(size.width), height: Int(size.height))
        guard whole.width > 0, whole.height > 0 else { return nil }
        // A region that misses the framebuffer is a layout that has not
        // caught up with a resize; all of the picture is better than none.
        let shown = region?.clipped(width: whole.width, height: whole.height) ?? whole
        let width = shown.width
        let height = shown.height

        if pool == nil || poolWidth != width || poolHeight != height
            || poolOrigin.x != shown.x || poolOrigin.y != shown.y {
            reset()
            pool = Self.makePool(width: width, height: height)
            poolWidth = width
            poolHeight = height
            poolOrigin = (shown.x, shown.y)
        }
        guard let pool else { return nil }

        generation &+= 1
        history.append((generation, damage))
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }

        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created)
                == kCVReturnSuccess,
              let buffer = created else {
            forgetSurfaces()
            return nil
        }
        let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
        let surfaceID = surface.map(IOSurfaceGetID)

        var needed = FramebufferDamage.everything
        if let surfaceID,
           let known = surfaceGenerations[surfaceID],
           let oldest = history.first,
           known &+ 1 >= oldest.generation {
            needed = .nothing
            for entry in history where entry.generation > known {
                needed.formUnion(entry.damage)
            }
        } else if let surface {
            tag(buffer, surface: surface)
        }

        let rects = needed.coversEverything
            ? [shown]
            : needed.clipped(width: whole.width, height: whole.height)
        CVPixelBufferLockBaseAddress(buffer, [])
        let copied: Bool
        if let base = CVPixelBufferGetBaseAddress(buffer),
           CVPixelBufferGetWidth(buffer) == width,
           CVPixelBufferGetHeight(buffer) == height {
            copied = framebuffer.copyOpaqueBGRA(
                rects,
                to: base,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                origin: (shown.x, shown.y),
                width: width,
                height: height)
        } else {
            copied = false
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        guard copied else {
            forgetSurfaces()
            return nil
        }
        lastCopiedPixelCount = rects.reduce(0) { total, rect in
            let columns = min(rect.x + rect.width, shown.x + width) - max(rect.x, shown.x)
            let rows = min(rect.y + rect.height, shown.y + height) - max(rect.y, shown.y)
            return total + max(0, columns) * max(0, rows)
        }
        if let surfaceID {
            surfaceGenerations[surfaceID] = generation
            if let oldest = history.first {
                // A surface older than the history is copied whole anyway.
                surfaceGenerations = surfaceGenerations.filter {
                    $0.value &+ 1 >= oldest.generation
                }
            }
        }
        return buffer
    }

    /// After a frame that could not be made, no surface's history can be
    /// trusted: the damage handed in was not applied to anything.
    private func forgetSurfaces() {
        surfaceGenerations.removeAll(keepingCapacity: true)
    }

    private func tag(_ buffer: CVPixelBuffer, surface: IOSurfaceRef) {
        guard let colorSpace else { return }
        CVBufferSetAttachment(
            buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
        if let propertyList = colorSpace.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, propertyList)
        } else if let name = colorSpace.name {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, name)
        }
    }

    private static func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 3,
        ]
        let pixelAttributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfaceCoreAnimationCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            pixelAttributes as CFDictionary,
            &pool) == kCVReturnSuccess else { return nil }
        return pool
    }
}
