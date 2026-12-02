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
    uint dimNow = LDimension(frame);
    bool useHW = (HW_RAY_TRACING != 0) && HasHardwareRT();

    // Cloud coverage: clouds alpha-blend over the sky (alpha 0.5), so the stored alpha rises with coverage. Sky-facing pixels only.
    float cover = 0.0;
    if (depth > 0.0001 && raw.a < 0.99 && raw.a > 0.52 && ReconstructWorldDir(uv, frame).y > 0.04) cover = saturate((raw.a - 0.5) / 0.45);

#if RT_GI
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


#if DUST_MOTES
    // Volumetric sunbeams with floating dust: march the view ray, test sun visibility at each sample with a shadow ray, and add
    // in-scattered light plus drifting luminous motes only where the sample is sunlit. Beams (sun on some samples, shadow on others)
    // read strongly; open air gets only a faint veil.
    if (useHW && dimNow == 0u && depth > 0.0001) {
        float3 sunD = normalize(frame.sun.xyz);
        float rainK = frame.sun.w;
        if (sunD.y > 0.02 && rainK > 0.3) {
            float3 vdir = ReconstructWorldDir(uv, frame);
            float3 relP = ReconstructRelPos(uv, depth, frame);
            float maxT = min(length(relP), 24.0);
            float jit = InterleavedGradientNoise(float2(tid.xy), frame.prevCamDelta.w);
            float litSum = 0.0, shadowSum = 0.0, moteSum = 0.0;
            const int kN = 6;
            [loop]
            for (int si = 0; si < kN; si++) {
                float tt = (float(si) + jit) / float(kN) * maxT;
                float3 sp = vdir * tt;
                bool blocked = TraceHardwareShadowRay(sp, sunD, 0.05, 48.0);
                if (blocked) { shadowSum += 1.0; continue; }
                litSum += 1.0;
                float3 wpos = float3(frame.cameraBlock.xyz) + frame.cameraFrac.xyz + sp;
                float3 drift = float3(sin(g_comp.time * 0.11 + wpos.y), g_comp.time * 0.03, cos(g_comp.time * 0.09 + wpos.x)) * 0.6;
                float3 mp = (wpos + drift) * 5.0;
                float3 mc = floor(mp);
                float3 mh = LHash33(mc);
                float3 mf = frac(mp) - 0.5 - (mh - 0.5) * 0.6;
                float mote = step(0.965, mh.x) * smoothstep(0.30, 0.0, length(mf));
                float twinkle = 0.55 + 0.45 * sin(g_comp.time * (1.5 + 4.0 * mh.y) + mh.z * 40.0);
                moteSum += mote * twinkle * (1.0 - tt / (maxT + 1.0) * 0.5);
            }
            float litF = litSum / float(kN);
            float beam = (shadowSum > 0.5 && litSum > 0.5) ? 1.0 : 0.12;
            float3 sunC = LSunTransmittance(sunD.y, LAerosol(float(ATMOSPHERE_HAZE))) * 3.4 * smoothstep(0.02, 0.15, sunD.y);
            float cosV = saturate(dot(vdir, sunD));
            float phase = 0.35 + 1.4 * pow(cosV, 6.0);
            col += sunC * litF * beam * phase * (maxT / 24.0) * 0.16 * rainK;
            col += sunC * moteSum * beam * 2.2 * rainK;
        }
    }
#endif

    StoreComputeOutput(tid.xy, float4(max(col, 0.0), cover));
}
