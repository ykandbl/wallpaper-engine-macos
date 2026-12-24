//
//  WEVideoColorConversion.swift
//  Wallpaper Engine for macOS
//
//  BT.709 video-range conversion shared by the scene video texture runtime
//  and its focused Metal tests.
//

import Foundation

public enum WEVideoColorConversion {
    public static let functionName = "we_nv12_bt709_video_range_to_bgra"

    public static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void we_nv12_bt709_video_range_to_bgra(
        texture2d<float, access::sample> luma [[texture(0)]],
        texture2d<float, access::sample> chroma [[texture(1)]],
        texture2d<float, access::write> output [[texture(2)]],
        uint2 gid [[thread_position_in_grid]])
    {
        if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
            return;
        }

        constexpr sampler nearestSampler(
            coord::pixel,
            address::clamp_to_edge,
            filter::nearest
        );
        constexpr sampler linearSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );

        float y = luma.sample(nearestSampler, float2(gid) + 0.5).r;
        float2 outputSize = float2(output.get_width(), output.get_height());
        float2 chromaLocation = (float2(gid) + float2(1.0, 0.5)) / outputSize;
        float2 uv = chroma.sample(linearSampler, chromaLocation).rg;

        float scaledY = 1.16438356 * (y - (16.0 / 255.0));
        float cb = uv.x - (128.0 / 255.0);
        float cr = uv.y - (128.0 / 255.0);
        float3 rgb = float3(
            scaledY + 1.79274107 * cr,
            scaledY - 0.21324861 * cb - 0.53290933 * cr,
            scaledY + 2.11240179 * cb
        );
        output.write(float4(clamp(rgb, 0.0, 1.0), 1.0), gid);
    }
    """

    public static func bt709VideoRangeRGB(
        y: Float,
        cb: Float,
        cr: Float
    ) -> SIMD3<Float> {
        let scaledY = 1.16438356 * (y - (16.0 / 255.0))
        let centeredCb = cb - (128.0 / 255.0)
        let centeredCr = cr - (128.0 / 255.0)
        return SIMD3(
            min(max(scaledY + 1.79274107 * centeredCr, 0), 1),
            min(max(scaledY - 0.21324861 * centeredCb - 0.53290933 * centeredCr, 0), 1),
            min(max(scaledY + 2.11240179 * centeredCb, 0), 1)
        )
    }
}
