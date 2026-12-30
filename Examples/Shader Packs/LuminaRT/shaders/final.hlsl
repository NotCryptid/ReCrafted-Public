// LuminaRT final pass: multi-radius HDR bloom, ACES-style filmic tone mapping, split-toned warm/cool grade,
// dimension and sunset aware colour, vignette and a touch of film grain.
#include "pack_config.hlsli"
#include "shaderpack.hlsli"
#include "lib/lumina.hlsli"
#include "lib/tonemap.hlsli"
#include "lib/weather.hlsli"

float3 BloomTap(float2 uv, float2 off) {
    float3 s = SampleColortex(g_comp.inTex, uv + off).rgb;
    float l = LLuma(s);
    // soft-knee threshold: only radiance well above diffuse white blooms
    float k = smoothstep(1.6, 6.0, l);
    return s * k;
}

[RootSignature(RC_ROOTSIG)]
float4 FinalPS(CompositeVSOut i) : SV_Target0 {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];
    // Lens droplets and Nether heat shimmer refract the sample position (lib/weather.hlsli)
    float lensMask = 0.0, lensShine = 0.0;
    float2 uv = LLensUV(i.uv, frame, g_comp.outW / g_comp.outH, g_comp.time, lensMask, lensShine);
    uv += LHeatShimmer(i.uv, g_comp.inTex, frame, g_comp.time, float2(g_comp.outW, g_comp.outH));
    float2 centered = uv - 0.5;
    float r2 = dot(centered, centered);
    uint dim = LDimension(frame);

#if CHROMATIC_ABERRATION
    float2 caOff = centered * (r2 * 0.004);
    float3 hdr = float3(SampleColortex(g_comp.inTex, uv + caOff).r, SampleColortex(g_comp.inTex, uv).g, SampleColortex(g_comp.inTex, uv - caOff).b);
#else
    float3 hdr = SampleColortex(g_comp.inTex, uv).rgb;
#endif

    // Layered rain streaks and splashes, then the lens drops' own shading
    hdr = LRainOverlay(hdr, uv, SampleDepth(uv), frame, float2(g_comp.outW, g_comp.outH), g_comp.time);
    hdr = LLensShade(hdr, lensMask, lensShine, frame);

    if (float(SHARPNESS) > 0.001) {
        // gentle unsharp mask clamped to the local neighbourhood range: no halos or ringing around edges
        float2 tx1 = float2(g_comp.invW, g_comp.invH);
        float3 n0 = SampleColortex(g_comp.inTex, uv + float2(tx1.x, 0)).rgb;
        float3 n1 = SampleColortex(g_comp.inTex, uv - float2(tx1.x, 0)).rgb;
        float3 n2 = SampleColortex(g_comp.inTex, uv + float2(0, tx1.y)).rgb;
        float3 n3 = SampleColortex(g_comp.inTex, uv - float2(0, tx1.y)).rgb;
        float3 blur = (n0 + n1 + n2 + n3) * 0.25;
        float3 lo = min(hdr, min(min(n0, n1), min(n2, n3)));
        float3 hi = max(hdr, max(max(n0, n1), max(n2, n3)));
        hdr = clamp(hdr + (hdr - blur) * float(SHARPNESS) * 0.6, lo, hi);
    }

#if BLOOM_ENABLED
    {
        float2 tx = float2(g_comp.invW, g_comp.invH);
        float pxScale = g_comp.outH / 720.0;
        float n = InterleavedGradientNoise(uv * float2(g_comp.outW, g_comp.outH), 0.0);
        float3 near = 0.0, far = 0.0;
        // In the End the wide ring is left out: spread that thin around the black hole, its samples show as sparkling dots on the black
        // sky (which draws its own glow there). The near ring takes more taps to stay smooth.
        bool wide = dim != 2u;
        int taps = wide ? 12 : 32;
        [loop]
        for (int k = 0; k < taps; k++) {
            float a = (float(k) + n) * 2.39996323;
            float rr = sqrt((float(k) + 0.5) / float(taps));
            float2 d = float2(cos(a), sin(a)) * rr;
            near += BloomTap(uv, d * tx * 26.0 * pxScale);
            if (wide) far += BloomTap(uv, d * tx * 110.0 * pxScale);
        }
        near /= float(taps); far /= float(taps);
        float3 bloomTint = (dim == 2u) ? float3(1.0, 0.96, 0.9) : float3(1.0, 0.94, 0.88);
        hdr += (near * 0.55 + far * 0.75) * float(BLOOM_STRENGTH) * 0.8 * bloomTint * ((dim == 1u && NETHER_ATMOSPHERE) ? 1.9 : 1.0);
    }
#endif

    float lumaIn = LLuma(hdr);
    // eye adaptation: brighter exposure as the sun sets, so nights stay readable without flattening the day
    float nightLift = (dim == 0u) ? smoothstep(0.05, -0.25, g_comp.sunElevation) : 0.0;
    hdr *= float(EXPOSURE) * 0.95 * (1.0 + nightLift * 1.6);

#ifdef TONEMAP_MODE_AGX
    float3 mapped = ToneMapAgX(hdr);
#elif defined(TONEMAP_MODE_ACES)
    float3 mapped = ToneMapACES(hdr);
#elif defined(TONEMAP_MODE_VANILLA)
    float3 mapped = pow(saturate(hdr), 1.0 / 2.2);
#else
    float3 mapped = ToneMapIterationFilmic(hdr);
#endif

    float sunY = g_comp.sunElevation;
    float golden = (dim == 0u) ? exp(-pow(max(sunY, 0.0) * 5.0, 2.0)) : 0.0;   // 1 near the horizon, 0 at midday
    mapped = ApplyColorGrading(mapped, float(SATURATION), float(CONTRAST), float(WARMTH), golden, dim);

    float vig = 1.0 - saturate(r2 * 1.7) * float(VIGNETTE_STRENGTH);
    mapped *= vig;
    // fine film grain, removes 8-bit banding in the smooth sky gradients
    float grain = (InterleavedGradientNoise(uv * float2(g_comp.outW, g_comp.outH), 3.0) - 0.5) * (0.9 / 255.0);
    mapped += grain;

    float3 outc = saturate(mapped);
    if ((g_comp.flags & 1) != 0) outc = pow(outc, 2.2);   // the output surface is sRGB: hardware re-encodes
    return float4(outc, 1.0);
}
