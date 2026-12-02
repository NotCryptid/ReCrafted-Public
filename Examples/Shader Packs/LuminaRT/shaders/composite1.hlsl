// LuminaRT pass 2: temporal accumulation (smooths the stochastic ray-traced shadow penumbrae, AO and god rays).
// This is the last composite stage, so its output is also the history buffer: nothing that must not accumulate runs after it.
#include "pack_config.hlsli"
#include "shaderpack.hlsli"
#include "lib/lumina.hlsli"

[RootSignature(RC_ROOTSIG)]
float4 CompositePS(CompositeVSOut i) : SV_Target0 {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];
    float4 srcc = SampleColortex(g_comp.inTex, i.uv);
    float3 col = srcc.rgb;

#if TEMPORAL_DENOISE
    float depth = SampleDepth(i.uv);
    if ((g_comp.flags & 2) != 0 && depth > 0.0001) {
        float3 relPos = ReconstructRelPos(i.uv, depth, frame);
        float2 prevUV = ReprojectPrevUV(relPos, frame);
        if (prevUV.x > 0.001 && prevUV.x < 0.999 && prevUV.y > 0.001 && prevUV.y < 0.999) {
            float2 tx = float2(g_comp.invW, g_comp.invH);
            float3 m1 = col, m2 = col * col;
            static const float2 kOff[8] = { float2(-1, -1), float2(0, -1), float2(1, -1), float2(-1, 0),
                                            float2(1, 0), float2(-1, 1), float2(0, 1), float2(1, 1) };
            [unroll]
            for (int k = 0; k < 8; k++) {
                float3 s = SampleColortex(g_comp.inTex, i.uv + kOff[k] * tx).rgb;
                m1 += s; m2 += s * s;
            }
            m1 /= 9.0; m2 /= 9.0;
            float3 sigma = sqrt(max(m2 - m1 * m1, 0.0));
            float3 lo = m1 - sigma * 1.6, hi = m1 + sigma * 1.6;
            float3 prevCol = clamp(SampleColortex(g_comp.prevTex, prevUV).rgb, lo, hi);
            float blend = 0.94;
            // Fast-moving surfaces: history confidence drops with reprojection distance
            float motion = length((prevUV - i.uv) * float2(g_comp.outW, g_comp.outH));
            blend *= saturate(1.0 - motion * 0.22);
            col = lerp(col, prevCol, blend);
        }
    }
#endif
    return float4(max(col, 0.0), 1.0);
}
