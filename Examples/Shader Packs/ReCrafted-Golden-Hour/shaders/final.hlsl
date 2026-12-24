#include "pack_config.hlsli"   // the settings below, as #defines
#include "shaderpack.hlsli"

// How far a pixel is from the camera, in blocks. The sky counts as very far.
float DistanceAt(float2 uv, ConstantBuffer<FrameConstants> frame) {
    float depth = SampleDepth(uv);
    return depth <= 0.0 ? 1000.0 : length(ReconstructRelPos(uv, depth, frame));
}

[RootSignature(RC_ROOTSIG)]
float4 FinalPS(CompositeVSOut i) : SV_Target0 {
    float3 col = SampleColortex(g_comp.inTex, i.uv).rgb;

    // Warm the highlights and cool the shadows.
    float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
    float3 tint = lerp(float3(0.92, 0.96, 1.08), float3(1.10, 1.02, 0.90), saturate(luma * 1.4));
    col = lerp(col, col * tint, float(WARMTH));
    col = lerp(float3(luma, luma, luma), col, float(SATURATION));

#if INK_OUTLINES
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];   // camera and matrices
    // A dark line where the distance jumps between neighbouring pixels.
    float2 px = float2(ddx(i.uv.x), ddy(i.uv.y));
    float here = DistanceAt(i.uv, frame);
    float jump = abs(DistanceAt(i.uv + float2(px.x, 0.0), frame) - here)
               + abs(DistanceAt(i.uv + float2(0.0, px.y), frame) - here);
    col *= 1.0 - 0.6 * smoothstep(0.08, 0.2, jump / max(here, 1.0));
#endif

    float2 fromCentre = i.uv - float2(0.5, 0.5);
    col *= 1.0 - float(VIGNETTE) * dot(fromCentre, fromCentre);
    return float4(saturate(col), 1.0);
}
