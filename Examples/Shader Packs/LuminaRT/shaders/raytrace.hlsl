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
    if (useHW && depth > 0.0001 && raw.a < 0.99 && raw.a > 0.4) {
        float3 relPos = ReconstructRelPos(uv, depth, frame);
        float dist = length(relPos);
        if (dist < 70.0) {
            float3 normal = ReconstructNormalFromDepth(uv, frame);
#if RC_DLSS_RR
            float noise = InterleavedGradientNoise(float2(tid.xy), frame.prevCamDelta.w);
#else
            float noise = InterleavedGradientNoise(float2(tid.xy), 0.0);
#endif
            float3 origin = relPos + normal * max(0.03, dist * 0.002);
            float2 xi = frac(float2(noise, noise * 1.37 + 0.31));
            float3 dir = LCosineDir(normal, xi);
            // the Nether's glowing blocks (lava, glowstone, shroomlight, fire) light their surroundings farther and stronger
            float giRange = (dimNow == 1u && NETHER_ATMOSPHERE) ? 22.0 : 14.0;
            float giBoost = (dimNow == 1u && NETHER_ATMOSPHERE) ? 2.2 : 1.0;
            LRTHit hit = LTraceClosest(frame, origin, dir, giRange, g_comp.blockTexIdx);
            if (hit.hit) {
                LLight key = LKeyLight(frame);
                float3 bounce = LShadeHit(hit, frame, key, LAmbient(float3(0, 1, 0), frame, key));
                float atten = saturate(1.0 - hit.t / giRange);
                col += col * bounce * (float(RT_GI_INTENSITY) * 0.9 * giBoost * atten * (1.0 - smoothstep(40.0, 70.0, dist)));
            }
        }
    }
#endif


#if DUST_MOTES
    // Sunbeams and dust, ONLY when the camera is in an enclosed space (rooms, caves): a roof above it and walls on most sides.
    // Lit samples come through windows, doors or cave mouths, tinted by glass. Open air and open-sided overhangs get nothing.
    // Haze: 8 jittered samples along the view ray. Motes: three depth bands of a world-space grid; a mote is drawn only where the view
    // ray passes within ~1.4 pixels of it, so it is always 1-3 px wide whatever the resolution, FOV or distance.
    if (useHW && dimNow == 0u) {
        float3 sunD = normalize(frame.sun.xyz);
        float rainK = frame.sun.w;
        if (sunD.y > 0.02 && rainK > 0.3) {
            float3 vdir = ReconstructWorldDir(uv, frame);
            // sky (depth 0) has no position: the ray simply runs its full length
            float sceneT = depth > 1e-6 ? length(ReconstructRelPos(uv, depth, frame)) : 1e5;
            float maxT = min(sceneT, 24.0);
            float jit = InterleavedGradientNoise(float2(tid.xy), 0.0);
#if RC_DLSS_RR
            jit = frac(jit + frame.prevCamDelta.w * 0.61803398875);
#endif
            float3 sunC = LSunTransmittance(sunD.y, LAerosol(float(ATMOSPHERE_HAZE))) * 3.4 * smoothstep(0.02, 0.15, sunD.y);
            float cosV = saturate(dot(vdir, sunD));
            float phase = 0.30 + 1.5 * pow(cosV, 5.0);
            uint bt = g_comp.blockTexIdx;
            // one answer for the whole screen: testing a point along each pixel's ray drew the roof's outline across the sky
            float enc = smoothstep(0.15, 0.85, LEnclosure(frame, 0.0, bt));
            if (enc > 0.02) {
                float walls = 0.0;
                walls += LSolidAlong(frame, 0.0, float3(0.995, 0.1, 0.0), 30.0, bt) ? 1.0 : 0.0;
                walls += LSolidAlong(frame, 0.0, float3(-0.995, 0.1, 0.0), 30.0, bt) ? 1.0 : 0.0;
                walls += LSolidAlong(frame, 0.0, float3(0.0, 0.1, 0.995), 30.0, bt) ? 1.0 : 0.0;
                walls += LSolidAlong(frame, 0.0, float3(0.0, 0.1, -0.995), 30.0, bt) ? 1.0 : 0.0;
                enc *= saturate((walls - 2.0) * 0.5);   // three sides closed: half, four: full
            }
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

            // Motes: dense glitter of fine dust plus a few soft bokeh specks, only inside the lit beam (the haze loop above found no sun along
            // rays that miss it, so those pixels skip this). The dust lives on a lattice of world-aligned planes (spacing S, in-plane cell w);
            // every plane the ray crosses is tested for a mote near the crossing point, so each mote is a fixed point in the world and moves
            // consistently with the camera (no crawling or flicker). Specks are anti-aliased to ~1 px; sub-pixel ones just get dimmer.
            if (dot(hazeAcc, 1.0) > 0.012) {
                float pixAng = 2.0 * frame.camForward.w / g_comp.outH;
                float3 camAbs = float3(frame.cameraBlock.xyz) + frame.cameraFrac.xyz;
                float3 moteAcc = 0.0;
                float tEnd = min(sceneT, 14.0);
                int queries = 0;
                [unroll]
                for (int fam = 0; fam < 2; fam++) {
                    // family 0: fine glitter (thousands per beam); family 1: a few large soft specks
                    float S = (fam == 0) ? 0.62 : 1.6;
                    float w = (fam == 0) ? 0.105 : 0.5;
                    float pres = ((fam == 0) ? 0.5 : 0.06) * float(DUST_DENSITY);
                    float rhoLo = (fam == 0) ? 0.0025 : 0.018, rhoHi = (fam == 0) ? 0.008 : 0.040;
                    float gain = (fam == 0) ? 1.7 : 0.5;
                    [unroll]
                    for (int ax = 0; ax < 3; ax++) {
                        float va = vdir[ax];
                        if (abs(va) < 0.05) continue;
                        float ca = camAbs[ax];
                        float stepK = (va > 0.0) ? 1.0 : -1.0;
                        float k = (va > 0.0) ? ceil((ca + va * 0.3) / S) : floor((ca + va * 0.3) / S);
                        int ia = (ax + 1) % 3, ib = (ax + 2) % 3;
                        [loop]
                        for (int it = 0; it < 14; it++, k += stepK) {
                            float tk = (k * S - ca) / va;
                            if (tk > tEnd) break;
                            float3 qa = camAbs + vdir * tk;
                            float3 hk = LHash33(float3(k, float(ax) + 7.0 * float(fam), 3.1));
                            float2 sh = (hk.xy - 0.5) * 0.02 * g_comp.time + hk.z * 97.0;   // slow per-plane drift: the whole dust lattice is carried along
                            float2 plane = float2(qa[ia], qa[ib]) - sh;
                            float2 cell = floor(plane / w);
                            float3 h = LHash33(float3(cell, k * 1.37 + float(ax) * 11.0 + float(fam) * 5.0));
                            if (h.x > pres) continue;
                            // the mote may sit anywhere inside its cell (and a quarter-cell beyond: neighbours overlap, so no cell edge is ever visible)
                            float3 h2 = LHash33(h * 91.7 + 3.0);
                            float2 cc = (cell + 0.5 + 1.1 * (h2.xy - 0.5)) * w;
                            float ph = g_comp.time * (0.25 + 0.5 * h2.z) + h.y * 40.0;      // gentle swirl
                            cc += float2(sin(ph), cos(ph * 0.83 + 1.3)) * 0.2 * w;
                            float3 mAbs; mAbs[ax] = k * S; mAbs[ia] = cc.x + sh.x; mAbs[ib] = cc.y + sh.y;
                            float3 rel = mAbs - camAbs;
                            float tc = dot(rel, vdir);
                            if (tc < 0.3 || tc > tEnd) continue;
                            float dperp = length(cross(rel, vdir));
                            float rho = lerp(rhoLo, rhoHi, h.y * h.y * h.y) * float(DUST_SIZE);
                            float foot = 0.6 * tc * pixAng;                                 // ~0.6 px radius: motes are never larger than ~1.5 px
                            float rr = max(rho, foot);
                            float a = 1.0 - smoothstep(0.0, rr, dperp);
                            a *= a;
                            if (a <= 0.004) continue;
                            // sub-pixel motes keep their energy ratio, so far ones read as dim glitter
                            float energy = min(1.0, (rho * rho) / (rr * rr)) * a;
                            float bright = 0.15 + 1.6 * h.z * h.z * h.z * h.z;
                            if (queries >= 6) continue;
                            float3 tr = LShadowTransmit(frame, vdir * tc, sunD, 48.0, bt);
                            queries++;
                            if (dot(tr, 1.0) < 0.1) continue;
                            float twinkle = 0.8 + 0.2 * sin(g_comp.time * (0.5 + 1.2 * h2.x) + h2.y * 60.0);   // slow and smooth: no flicker
                            moteAcc += tr * (energy * bright * twinkle * gain * (1.0 - 0.45 * saturate(tc / 14.0)));
                        }
                    }
                }
                col += sunC * moteAcc * rainK * enc * smoothstep(0.01, 0.12, dot(hazeAcc, 0.333));
            }
            }
        }
    }
#endif

#if NETHER_EMBERS
    // Nether: tiny, stable embers, ash and spores drifting up through the haze. No rays needed: three depth bands of a world-space grid, a mote is
    // drawn only where the view ray passes within ~1.4 pixels of it, so it stays 1-3 px wide whatever the resolution or distance.
    if (dimNow == 1u && depth > 0.0001) {
        float3 vdirN = ReconstructWorldDir(uv, frame);
        float sceneTN = length(ReconstructRelPos(uv, depth, frame));
        float pixAngN = 2.0 * frame.camForward.w / g_comp.outH;
        float3 camAbsN = float3(frame.cameraBlock.xyz) + frame.cameraFrac.xyz;
        // biome decides what floats here: red haze = glowing embers, teal/blue haze = spores, grey-violet haze = pale ash
        float3 hz = LSrgbToLinear(frame.fogRGB.rgb);
        hz /= max(hz.r + hz.g + hz.b, 1e-4);
        float wEmber = saturate((hz.r - 0.45) * 5.0);
        float wSpore = saturate((hz.g + hz.b - 0.62) * 5.0) * (1.0 - wEmber);
        float3 moteCol = lerp(lerp(float3(0.85, 0.82, 0.95) * 2.4, float3(0.30, 0.95, 0.80) * 3.4, wSpore), float3(1.0, 0.42, 0.10) * 5.0, wEmber);
        float3 moteAccN = 0.0;
        static const float kBT[3] = { 0.8, 3.0, 8.0 };
        static const float kBD[3] = { 2.6, 6.0, 16.0 };
        static const float kBW[3] = { 0.7, 1.4, 2.8 };
        [unroll]
        for (int bn = 0; bn < 3; bn++) {
            [unroll]
            for (int sn = 0; sn < 3; sn++) {
                float tS = kBT[bn] + kBD[bn] * (0.17 + 0.33 * float(sn));
                if (tS > sceneTN) continue;
                float W = kBW[bn];
                float3 drift = float3(0.012, -0.05, 0.009) * g_comp.time;   // upward and slightly sideways
                float3 cell = floor((camAbsN + vdirN * tS) / W + drift);
                float3 h = LHash33(cell + float(bn) * 31.7);
                if (h.x > 0.40) continue;
                float3 wob = float3(sin(g_comp.time * 0.31 + h.y * 40.0), sin(g_comp.time * 0.23 + h.z * 40.0), sin(g_comp.time * 0.27 + h.x * 90.0)) * 0.12;
                float3 cw = (cell + 0.15 + 0.7 * LHash33(cell * 1.7 + 5.0) + wob - drift) * W;
                float3 m = cw - camAbsN;
                float tc = dot(m, vdirN);
                if (tc < 0.3 || tc > sceneTN) continue;
                float dperp = length(m - vdirN * tc);
                float a = smoothstep(1.4 * tc * pixAngN, 0.0, dperp);
                if (a <= 0.0) continue;
                float tw = 0.85 + 0.15 * sin(g_comp.time * (0.8 + 1.6 * h.y) + h.z * 60.0);
                moteAccN += a * tw * (1.0 - 0.6 * saturate(tc / 40.0));
            }
        }
        col += moteCol * moteAccN * 0.8;
    }
#endif

    StoreComputeOutput(tid.xy, float4(max(col, 0.0), cover));
}
