
import Foundation
import Metal

public final class WERefractSnapshotProvider {

    // MARK: - Public

    /// Last-allocated snapshot texture. nil before first allocation and
    /// after release. Exposed (read-only) for diagnostics + tests.
    public private(set) var snapshotTexture: MTLTexture?

    public init(device: MTLDevice) {
        self.device = device
    }

    /// Returns a snapshot texture matching `reference`'s width / height /
    /// pixel format. Allocates on first call; reuses across frames when
    /// dimensions match.
    ///
    /// Requires `reference.usage` to include `.shaderRead`. The returned
    /// texture has both `.shaderRead` and `.renderTarget` (latter so that
    /// callers can target it from a render pass if ever needed; current
    /// path uses `MTLBlitCommandEncoder.copy` which does not require it,
    /// but cheap to keep flexible).
    ///
    /// Returns nil if the device cannot allocate (very-low-memory
    /// scenarios). Caller must handle nil — see SceneRenderer's REFRACT
    /// path for the throttled-warning + skip-particle behaviour.
    ///
    /// _Validates: Requirements 3.1, 3.5, 3.6, 11.5._
    public func getOrCreate(matching reference: MTLTexture) -> MTLTexture? {
        if let existing = snapshotTexture,
           existing.width == reference.width,
           existing.height == reference.height,
           existing.pixelFormat == reference.pixelFormat {
            return existing
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: reference.pixelFormat,
            width: reference.width,
            height: reference.height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private

        guard let newTexture = device.makeTexture(descriptor: descriptor) else {
            // Allocation failed — leave snapshotTexture as-is (might still
            // be a stale-size texture from previous frame, which is better
            // than crashing on nil bind).
            return nil
        }

        newTexture.label = "RefractSnapshotTexture"
        snapshotTexture = newTexture
        return newTexture
    }

    /// Drop the cached snapshot. Called at scene unload by SceneRenderer.
    public func release() {
        snapshotTexture = nil
    }

    // MARK: - Private

    private let device: MTLDevice
}
