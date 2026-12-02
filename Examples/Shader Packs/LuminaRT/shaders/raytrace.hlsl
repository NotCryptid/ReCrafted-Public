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
            LRTHit hit = LTraceClosest(frame, origin, dir, 14.0, g_comp.blockTexIdx);
            if (hit.hit) {
                LLight key = LKeyLight(frame);
                float3 bounce = LShadeHit(hit, frame, key, LAmbient(float3(0, 1, 0), frame, key));
                float atten = saturate(1.0 - hit.t / 14.0);
                col += col * bounce * (float(RT_GI_INTENSITY) * 0.9 * atten * (1.0 - smoothstep(40.0, 70.0, dist)));
            }
        }
    }
#endif


#if DUST_MOTES
    // Sunbeams and dust, ONLY in enclosed spaces (rooms, caves): a sample counts when it is lit by the sun (through windows, doors or
    // cave mouths, tinted by glass) and has solid blocks above it. Open air, forests and water get nothing.
    // Haze: 8 jittered samples along the view ray. Motes: three depth bands of a world-space grid; a mote is drawn only where the view
    // ray passes within ~1.4 pixels of it, so it is always 1-3 px wide whatever the resolution, FOV or distance.
    if (useHW && dimNow == 0u && depth > 0.0001) {
        float3 sunD = normalize(frame.sun.xyz);
        float rainK = frame.sun.w;
        if (sunD.y > 0.02 && rainK > 0.3) {
            float3 vdir = ReconstructWorldDir(uv, frame);
            float3 relP = ReconstructRelPos(uv, depth, frame);
            float sceneT = length(relP);
            float maxT = min(sceneT, 24.0);
            float jit = InterleavedGradientNoise(float2(tid.xy), 0.0);   // stable pattern: no per-frame variation
            float3 sunC = LSunTransmittance(sunD.y, LAerosol(float(ATMOSPHERE_HAZE))) * 3.4 * smoothstep(0.02, 0.15, sunD.y);
            float cosV = saturate(dot(vdir, sunD));
            float phase = 0.30 + 1.5 * pow(cosV, 5.0);
            uint bt = g_comp.blockTexIdx;
            // enclosure at the middle of the ray decides whether this pixel looks through an interior; open air costs nothing further
            float enc = smoothstep(0.15, 0.85, LEnclosure(frame, vdir * (maxT * 0.5), bt));
            if (enc > 0.02) {
            float3 hazeAcc = 0.0;
            const int kN = 12;
            [loop]
            for (int si = 0; si < kN; si++) {
                float tt = (float(si) + jit) / float(kN) * maxT;
                float3 sp = vdir * tt;
                // soft shaft edges: the sun is a disc, so jitter the ray within a small cone (stable per-pixel pattern)
                float3 sdir = LConeDir(sunD, 0.035, frac(float2(jit * 7.31 + float(si) * 0.618, jit * 13.7 + float(si) * 0.382)));
                float3 tr = LShadowTransmit(frame, sp, sdir, 48.0, bt);
                hazeAcc += tr;
            }
            hazeAcc /= float(kN);
            col += sunC * hazeAcc * phase * (maxT / 24.0) * 0.65 * rainK * enc;

            // motes
            float pixAng = 2.0 * frame.camForward.w / g_comp.outH;
            float3 camAbs = float3(frame.cameraBlock.xyz) + frame.cameraFrac.xyz;
            float3 moteAcc = 0.0;
            static const float kBandT[3] = { 0.8, 3.0, 8.0 };
            static const float kBandD[3] = { 2.2, 5.0, 14.0 };
            static const float kBandW[3] = { 0.6, 1.2, 2.4 };
            [unroll]
            for (int bi = 0; bi < 3; bi++) {
                [unroll]
                for (int ss = 0; ss < 3; ss++) {
                    float tS = kBandT[bi] + kBandD[bi] * (0.17 + 0.33 * float(ss));
                    if (tS > sceneT) continue;
                    float W = kBandW[bi];
                    float3 drift = float3(0.013, 0.008, 0.011) * g_comp.time;
                    float3 gp = (camAbs + vdir * tS) / W + drift;
                    float3 cell = floor(gp);
                    float3 h = LHash33(cell + float(bi) * 31.7);
                    if (h.x > 0.5) continue;                                  // sparse
                    float3 wob = float3(sin(g_comp.time * 0.23 + h.y * 40.0), sin(g_comp.time * 0.19 + h.z * 40.0), sin(g_comp.time * 0.27 + h.x * 90.0)) * 0.10;
                    float3 cw = (cell + 0.15 + 0.7 * LHash33(cell * 1.7 + 5.0) + wob - drift) * W;   // mote centre, absolute world
                    float3 m = cw - camAbs;                                   // camera-relative
                    float tc = dot(m, vdir);
                    if (tc < 0.3 || tc > sceneT) continue;
                    float dperp = length(m - vdir * tc);
                    float rPix = 1.4 * tc * pixAng;                            // ~1.4 pixel radius in world units
                    float a = smoothstep(rPix, 0.0, dperp);
                    if (a <= 0.0) continue;
                    float3 tr = LShadowTransmit(frame, m, sunD, 48.0, bt);
                    if (dot(tr, 1.0) < 0.15) continue;
                    float twinkle = 0.6 + 0.4 * sin(g_comp.time * (1.2 + 3.0 * h.y) + h.z * 60.0);
                    moteAcc += tr * a * twinkle * (1.0 - 0.5 * saturate(tc / 24.0));
                }
            }
            col += sunC * moteAcc * 0.9 * rainK * enc;
            }
        }
    }
#endif

    StoreComputeOutput(tid.xy, float4(max(col, 0.0), cover));
}
