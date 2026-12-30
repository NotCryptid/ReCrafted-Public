// LuminaRT pass 1: HDR sun disc and screen-space volumetric light shafts (god rays).
#include "pack_config.hlsli"
#include "shaderpack.hlsli"
#include "lib/lumina.hlsli"

#ifndef GOD_RAY_QUALITY
#define GOD_RAY_QUALITY 2
#endif
static const int kRaySamples = (GOD_RAY_QUALITY <= 1) ? 12 : (GOD_RAY_QUALITY == 2 ? 18 : 32);

[RootSignature(RC_ROOTSIG)]
float4 CompositePS(CompositeVSOut i) : SV_Target0 {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];
    float4 src = SampleColortex(g_comp.inTex, i.uv);
    float3 col = src.rgb;
    float cover = src.a;
    float depth = SampleDepth(i.uv);
    uint dim = LDimension(frame);
    if (dim != 0u) return float4(col, 0.0);

    float3 sunDir = normalize(frame.sun.xyz);
    float rain = frame.sun.w;
    float3 viewDir = ReconstructWorldDir(i.uv, frame);
    float3 sunCol = LSunTransmittance(sunDir.y, LAerosol(float(ATMOSPHERE_HAZE))) * smoothstep(-0.06, 0.02, sunDir.y);

    // The sky pass clamps the solar disc at the scene encoding's ceiling; restore the real HDR core where the sky is unobstructed.
    float skyOpen = (depth <= 0.0001) ? 1.0 : (cover > 0.02 ? 1.0 - cover : 0.0);
    if (skyOpen > 0.0) {
        float sunCos = dot(viewDir, sunDir);
        float disc = smoothstep(0.99996 - 0.00006, 0.99996 + 0.00003, sunCos);
        col += sunCol * disc * 60.0 * rain * skyOpen;
    }

#if GOD_RAYS
    if (sunDir.y > -0.12 && rain > 0.05) {
        float3 sunProj = ProjectRelPosToUV(sunDir * 100.0, frame);
        if (sunProj.z > 0.0 && dot(viewDir, sunDir) > 0.0) {
            float2 sunUV = sunProj.xy;
            float2 aspect = float2(g_comp.outW / g_comp.outH, 1.0);
            float2 toSun = sunUV - i.uv;
            float sunDist = length(toSun * aspect);
            // Cap the march length so the shafts stay a local effect even when the sun is far off-screen
            float2 delta = toSun * min(1.0, 0.75 / max(sunDist, 1e-3)) / float(kRaySamples);
            float2 pix = i.uv * float2(g_comp.outW, g_comp.outH);
#if RC_DLSS_RR
            float dither = InterleavedGradientNoise(pix, frame.prevCamDelta.w);
#else
            float dither = InterleavedGradientNoise(pix, 0.0);
#endif
            float2 suv = i.uv + delta * dither;
            float shaft = 0.0, wgt = 1.0, wsum = 0.0;
            [loop]
            for (int s = 0; s < kRaySamples; s++) {
                float2 q = suv;
                float inside = (q.x > 0.0 && q.x < 1.0 && q.y > 0.0 && q.y < 1.0) ? 1.0 : 0.0;
                float4 qs = SampleColortex(g_comp.inTex, q);
                float qd = SampleDepth(q);
                float open = (qd <= 0.0001) ? 1.0 : (qs.a > 0.02 ? 1.0 - qs.a : 0.0);
                shaft += open * inside * wgt;
                wsum += wgt;
                wgt *= 0.955;
                suv += delta;
            }
            shaft /= max(wsum, 1e-3);
            float cosV = saturate(dot(viewDir, sunDir));
            float phase = pow(cosV, 4.0) * 0.7 + pow(cosV, 1.2) * 0.14;
            // Low sun: long, strong shafts. High sun: faint.
            float elevBoost = lerp(1.6, 0.45, smoothstep(0.03, 0.55, sunDir.y));
            float horizon = smoothstep(-0.12, 0.0, sunDir.y);
            col += sunCol * shaft * phase * elevBoost * horizon * rain * float(GOD_RAY_STRENGTH) * 1.1;
        }
    }
#endif

    return float4(max(col, 0.0), cover);
}
