// LuminaRT pass 2: temporal accumulation (smooths the stochastic ray-traced shadow penumbrae, AO, GI and god rays).
// This is the last composite stage, so its output is also the history buffer: nothing that must not accumulate runs after it.
//
// History layout: rgb = colour, a = camera distance of the surface (0 = sky). The distance is what tells a real surface from a
// disocclusion, so history is only trusted where the previous frame saw the same surface at the reprojected spot. The history is
// resampled with a Catmull-Rom filter (a plain bilinear fetch blurs the whole picture a little more every frame while the camera
// moves) and clipped to the colour range of the current neighbourhood in YCoCg. While the camera turns or runs the blend stays high:
// only pixels that are genuinely new (disocclusions, block edits) fall back to a small edge-aware blur of the current frame.
#include "pack_config.hlsli"
#include "shaderpack.hlsli"
#include "lib/lumina.hlsli"

float3 ToYCoCg(float3 c) { return float3(0.25 * c.r + 0.5 * c.g + 0.25 * c.b, 0.5 * c.r - 0.5 * c.b, -0.25 * c.r + 0.5 * c.g - 0.25 * c.b); }
float3 FromYCoCg(float3 c) { return float3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z); }

/// 5-tap Catmull-Rom resample of the history (uses the hardware bilinear filter for the inner taps).
float4 SampleHistorySharp(float2 uv) {
    float2 texSize = float2(g_comp.outW, g_comp.outH);
    float2 pos = uv * texSize;
    float2 p1 = floor(pos - 0.5) + 0.5;
    float2 f = pos - p1;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 t12 = (p1 + w2 / w12) / texSize;
    float2 t0 = (p1 - 1.0) / texSize;
    float2 t3 = (p1 + 2.0) / texSize;
    float4 r = SampleColortex(g_comp.prevTex, float2(t12.x, t0.y)) * (w12.x * w0.y)
             + SampleColortex(g_comp.prevTex, float2(t0.x, t12.y)) * (w0.x * w12.y)
             + SampleColortex(g_comp.prevTex, t12) * (w12.x * w12.y)
             + SampleColortex(g_comp.prevTex, float2(t3.x, t12.y)) * (w3.x * w12.y)
             + SampleColortex(g_comp.prevTex, float2(t12.x, t3.y)) * (w12.x * w3.y);
    float ws = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    return r / ws;
}

/// 0 = history must be dropped now, 1 = trusted. Recent block changes (and crack stages) invalidate the pixels they can have changed:
/// the block and its surroundings (contact AO, bounce light, block light), and the sun-shadow line running away from it.
float EditConfidence(float3 relPos, float3 sunDir, ConstantBuffer<FrameConstants> frame) {
    float conf = 1.0;
    float now = frame.fog.z;
    [unroll]
    for (int k = 0; k < 8; k++) {
        float4 e = frame.blockEdits[k];
        if (e.w == 0.0) continue;
        bool crack = e.w < 0.0;
        float age = now - abs(e.w);
        if (age < 0.0 || age > 1.4) continue;
        float3 rel = float3(floor(e.xyz) + 0.5 - float3(frame.cameraBlock.xyz)) - frame.cameraFrac.xyz;
        float3 d = relPos - rel;
        float dl = length(d);
        float infl;
        if (crack) {
            infl = 1.0 - smoothstep(1.0, 2.2, dl);
        } else {
            infl = 1.0 - smoothstep(10.0, 16.0, dl);
            float s = -dot(d, sunDir);
            if (s > 0.0 && s < 110.0 && sunDir.y > 0.03) {
                float perp = length(d + sunDir * s);
                infl = max(infl, 1.0 - smoothstep(1.3 + 0.05 * s, 2.4 + 0.09 * s, perp));
            }
        }
        conf = min(conf, lerp(1.0, saturate(age / (crack ? 0.2 : 0.7)), infl));
    }
    return conf;
}

[RootSignature(RC_ROOTSIG)]
float4 CompositePS(CompositeVSOut i) : SV_Target0 {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];
    float4 srcc = SampleColortex(g_comp.inTex, i.uv);
    float3 col = srcc.rgb;
    float depth = SampleDepth(i.uv);
    // Sky and clouds: a cloud's depth is the noisy mean of a jittered march, so the surface test below would throw its history away every
    // frame and leave the march's dither pattern on screen. They are so far away that only the camera's rotation matters.
    bool skyPix = depth <= 0.0001;
    float3 relPos = skyPix ? ReconstructWorldDir(i.uv, frame) * 1000.0 : ReconstructRelPos(i.uv, depth, frame);
    float dist = length(relPos);
    bool far = skyPix || srcc.a > 0.004;

// With NVIDIA DLSS Ray Reconstruction (RC_DLSS_RR) the denoising and temporal accumulation already happened
// after raytrace.hlsl: this stage then only passes the colour (and the surface distance alpha) through.
// On Metal without RR (RC_METAL), per-frame noise is already disabled so skip the recursive Catmull-Rom
// history feedback loop (which otherwise ghosts/flickers and wastes bandwidth on mobile GPUs).
#if TEMPORAL_DENOISE && !RC_DLSS_RR && !defined(RC_METAL)
    float histTrust = 0.0;
    if ((g_comp.flags & 2) != 0) {
        float2 prevUV = ReprojectPrevUV(relPos, frame);
        if (prevUV.x > 0.001 && prevUV.x < 0.999 && prevUV.y > 0.001 && prevUV.y < 0.999) {
            float2 tx = float2(g_comp.invW, g_comp.invH);
            float3 yc = ToYCoCg(col);
            float3 m1 = yc, m2 = yc * yc;
            static const float2 kOff[8] = { float2(-1, -1), float2(0, -1), float2(1, -1), float2(-1, 0),
                                            float2(1, 0), float2(-1, 1), float2(0, 1), float2(1, 1) };
            [unroll]
            for (int k = 0; k < 8; k++) {
                float3 s = ToYCoCg(SampleColortex(g_comp.inTex, i.uv + kOff[k] * tx).rgb);
                m1 += s; m2 += s * s;
            }
            m1 /= 9.0; m2 /= 9.0;
            float3 sigma = sqrt(max(m2 - m1 * m1, 0.0));
            float3 lo = m1 - sigma * 1.35, hi = m1 + sigma * 1.35;

            float4 hist = SampleHistorySharp(prevUV);
            float expectedDist = length(relPos - frame.prevCamDelta.xyz);
            float depthErr = abs(hist.a - expectedDist) / max(expectedDist, 0.5);
            float same = (hist.a > 0.0) ? 1.0 - smoothstep(0.025, 0.07, depthErr) : 0.0;   // same surface as last frame?
            if (far) same = (hist.a <= 0.0 || hist.a > 90.0) ? 1.0 : 0.0;
            float3 histYC = clamp(ToYCoCg(max(hist.rgb, 0.0)), lo, hi);

            float3 sunD = normalize(frame.sun.xyz);
            float conf = EditConfidence(relPos, sunD, frame);
            float motion = length((prevUV - i.uv) * float2(g_comp.outW, g_comp.outH));
            float blend = 0.92 * same * conf * (1.0 - saturate(motion * 0.015));
            histTrust = blend / 0.92;
            col = FromYCoCg(lerp(yc, histYC, blend));
        }
    }
    // Pixels without trustworthy history keep only their own, noisy, samples: smooth them over the neighbours that lie on the same surface.
    if (histTrust < 0.98 && !skyPix) {
        float2 tx = float2(g_comp.invW, g_comp.invH);
        float3 acc = col;
        float wsum = 1.0;
        float yc0 = ToYCoCg(col).x;
        [unroll]
        for (int dy = -1; dy <= 1; dy++) {
            [unroll]
            for (int dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) continue;
                float2 uvn = i.uv + float2(dx, dy) * tx * 1.5;
                float dn = SampleDepth(uvn);
                float wd = 1.0 - smoothstep(0.02, 0.06, abs(dn - depth) / max(depth, 1e-4));
                float3 sn = SampleColortex(g_comp.inTex, uvn).rgb;
                float wc = 1.0 - smoothstep(0.25, 0.9, abs(ToYCoCg(sn).x - yc0) / max(yc0 + 0.05, 0.05));
                float w = wd * wc;
                acc += sn * w; wsum += w;
            }
        }
        col = lerp(col, acc / wsum, (1.0 - histTrust) * 0.7);
    }
#endif
    return float4(max(col, 0.0), skyPix ? 0.0 : dist);
}
