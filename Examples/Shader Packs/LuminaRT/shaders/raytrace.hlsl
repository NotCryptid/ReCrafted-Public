// LuminaRT stage 0 (compute): restores HDR from the packed scene target and adds one-bounce ray-traced colour bleeding.
// Shadows, contact AO and reflections are traced where the surface is shaded (gbuffers_terrain / gbuffers_water).
#include "pack_config.hlsli"
#include "shaderpack.hlsli"
#include "lib/lumina.hlsli"

float3 DecodeScene(float4 c) {
    // Pack-drawn pixels carry alpha = L_SCENE_A (< 0.99) and store radiance / K; everything else is stored as-is.
    return c.a < 0.99 ? c.rgb * L_SCENE_K : c.rgb;
}

[RootSignature(RC_ROOTSIG)]
[numthreads(8, 8, 1)]
void RaytraceCS(uint3 tid : SV_DispatchThreadID) {
    uint w = (uint)g_comp.outW;
    uint h = (uint)g_comp.outH;
    if (tid.x >= w || tid.y >= h) return;

    float2 uv = (float2(tid.xy) + 0.5) * float2(g_comp.invW, g_comp.invH);
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];
    float4 raw = SampleColortex(g_comp.inTex, uv);
    float3 col = DecodeScene(raw);
    float depth = SampleDepth(uv);

    // Cloud coverage: clouds alpha-blend over the sky (alpha 0.5), so the stored alpha rises with coverage. Sky-facing pixels only.
    float cover = 0.0;
    if (depth > 0.0001 && raw.a < 0.99 && raw.a > 0.52 && ReconstructWorldDir(uv, frame).y > 0.04) cover = saturate((raw.a - 0.5) / 0.45);

#if RT_GI
    bool useHW = (HW_RAY_TRACING != 0) && HasHardwareRT();
    if (useHW && depth > 0.0001 && raw.a < 0.99) {
        float3 relPos = ReconstructRelPos(uv, depth, frame);
        float dist = length(relPos);
        if (dist < 70.0) {
            float3 normal = ReconstructNormalFromDepth(uv, frame);
            float noise = InterleavedGradientNoise(float2(tid.xy), frame.prevCamDelta.w);
            float3 origin = relPos + normal * max(0.03, dist * 0.002);
            float2 xi = frac(float2(noise, noise * 1.37 + 0.31));
            float3 dir = LCosineDir(normal, xi);
            RTHit hit = TraceHardwareRay(origin, dir, 0.02, 14.0);
            if (hit.hit) {
                LLight key = LKeyLight(frame);
                LRTHit lh;
                lh.hit = true; lh.t = hit.t; lh.normal = hit.normal; lh.albedo = hit.albedo;
                lh.emissive = hit.emissive; lh.skyLight = hit.skyLight;
                float3 bounce = LShadeHit(lh, frame, key, LAmbient(float3(0, 1, 0), frame, key));
                float atten = saturate(1.0 - hit.t / 14.0);
                col += col * bounce * (float(RT_GI_INTENSITY) * 0.9 * atten * (1.0 - smoothstep(40.0, 70.0, dist)));
            }
        }
    }
#endif

    StoreComputeOutput(tid.xy, float4(max(col, 0.0), cover));
}
