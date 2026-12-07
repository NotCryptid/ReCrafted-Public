#pragma once
// LuminaRT screen-space weather and Nether atmosphere (original implementation). Include after shaderpack.hlsli and lumina.hlsli.
//
//  * Rain streaks   : depth-layered, wind-slanted streaks. Every layer is a shell at a fixed distance in front of the camera; a streak is a vertical
//                     segment in world space (so it parallaxes correctly) and is drawn only where the shell point is above the rain-landing
//                     heightmap (frame.weatherA: top of the highest block per column) and in front of the scene depth. No rain under roofs or canopies.
//  * Splashes       : rings and hopping droplets where the scene surface sits on the rain-landing height (ground, water, treetops).
//  * Lens droplets  : refractive drops on the camera lens (frame.weatherA.w = wetness), sliding down and fading.
//  * Heat shimmer   : Nether: gentle refraction above glowing lava.

#ifndef RAIN_STREAKS
#define RAIN_STREAKS 1
#endif
#ifndef RAIN_QUALITY
#define RAIN_QUALITY 2
#endif
#ifndef LENS_DROPS
#define LENS_DROPS 1
#endif
#ifndef NETHER_ATMOSPHERE
#define NETHER_ATMOSPHERE 1
#endif

static const float kRainLayerD[6] = { 1.5, 3.2, 6.0, 10.5, 17.0, 26.0 };

/// Streak coverage 0..1 along the view ray (`sceneT` = distance to the scene surface).
float LRainStreaks(ConstantBuffer<FrameConstants> frame, float3 camAbs, float3 vdir, float sceneH, float t, float pixAng) {
    float acc = 0.0;
    // Layers are vertical cylinders around the camera (a sphere would curve away from the vertical streaks)
    float hl = length(vdir.xz);
    if (hl < 0.03) return 0.0;
    float2 hd = vdir.xz / hl;
    float slope = vdir.y / hl;
    float thunder = frame.weatherB.y;
    float2 gust = LWind(float3(camAbs.x * 0.15, 0.0, camAbs.z * 0.15), t * 0.4);
    float2 slant = (float2(0.18, 0.07) + gust * 0.10) * (1.0 + thunder * 0.9);   // horizontal blocks travelled per block fallen
    int layers = (RAIN_QUALITY <= 1) ? 3 : (RAIN_QUALITY == 2 ? 5 : 6);
    [loop]
    for (int k = 0; k < layers; k++) {
        int li = (RAIN_QUALITY <= 1) ? k * 2 : k;                // quality 1: layers 0, 2, 4
        float rho = kRainLayerD[li];
        if (rho > sceneH) break;
        float3 P = float3(camAbs.x + hd.x * rho, camAbs.y + slope * rho, camAbs.z + hd.y * rho);
        float d = rho / hl;                                       // distance along the view ray
        if (d > 48.0) continue;
        float h;
        if (!LRainColumn(frame, P.xz, h)) continue;
        float roof = smoothstep(h - 0.25, h + 0.6, P.y);         // rain stops at the roof line
        if (roof <= 0.0) continue;
        float2 q = P.xz - slant * P.y;                            // constant along a slanted streak
        float W = 0.036 * rho + 0.035;
        float2 g = q / W;
        float2 cell = floor(g);
        float3 hh = LHash33(float3(cell, float(li) * 7.3 + 1.0));
        if (hh.x > 0.78) continue;
        float2 c = 0.22 + 0.56 * hh.yz;
        float dxz = length((frac(g) - c) * W);
        float r0 = 0.012 + 0.005 * hh.z;
        float r = max(r0, d * pixAng * 0.8);
        float lat = saturate(1.0 - dxz / r);
        lat = lat * lat * (3.0 - 2.0 * lat);
        float L = 1.1 + 0.22 * d;                                 // streak length in blocks
        float speed = 13.0 + 5.0 * hh.x;
        float per = L * (1.5 + 2.0 * hh.y);
        float s = frac((P.y + t * speed) / per + hh.z * 7.0);
        float u = s * per / L;
        float prof = (u < 1.0) ? smoothstep(0.0, 0.08, u) * (1.0 - 0.8 * u) : 0.0;
        float a = lat * prof * sqrt(min(1.0, r0 / r)) * roof * (1.0 - smoothstep(0.55, 1.0, d / 40.0));
        acc += a * (1.0 - acc);
    }
    return acc;
}

/// Splashes where the scene surface lies on the rain-landing height. x = ring strength, y = hopping droplet strength.
float2 LRainSplash(ConstantBuffer<FrameConstants> frame, float3 camAbs, float3 vdir, float sceneT, float t, float pixAng) {
    float3 S = camAbs + vdir * sceneT;
    float h;
    if (!LRainColumn(frame, S.xz, h)) return 0.0;
    float dy = S.y - h;
    if (dy < -0.16 || dy > 0.05) return 0.0;
    float foot = sceneT * pixAng;
    float distFade = 1.0 - smoothstep(10.0, 24.0, sceneT);
    float2 res = 0.0;
    // expanding rings: two drop cycles per half-block cell
    float2 g = S.xz * 2.0;
    float2 cell = floor(g), f = frac(g);
    [unroll]
    for (int j = 0; j < 2; j++) {
        float3 hj = LHash33(float3(cell, 3.1 + float(j) * 11.7));
        if (hj.x > 0.55) continue;
        float ph = frac(t * (0.85 + 0.5 * hj.y) + hj.z * 9.0);
        float2 cc = 0.2 + 0.6 * float2(hj.y, hj.z * 1.7 - floor(hj.z * 1.7));
        float rr = length(f - cc) * 0.5;                          // blocks
        float R = ph * 0.14;
        float w = max(0.012, foot * 0.9);
        float ring = saturate(1.0 - abs(rr - R) / w) * (1.0 - ph) * (1.0 - ph);
        res.x = max(res.x, ring);
    }
    res.x *= distFade;
    // droplets hopping off the surface: a ray through the slab 0.1 above it meets a droplet only while it passes that height
#if RAIN_QUALITY >= 3
    if (vdir.y < -0.12 && sceneT < 14.0) {
        float3 P2 = S - vdir * (0.1 / -vdir.y);
        float2 g2 = P2.xz * 3.5;
        float2 c2 = floor(g2);
        float3 hd = LHash33(float3(c2, 41.0));
        if (hd.x < 0.4) {
            float ph = frac(t * (1.1 + 0.6 * hd.y) + hd.z * 5.0);
            float yd = 0.25 * 4.0 * ph * (1.0 - ph);
            float2 cc = c2 + 0.2 + 0.6 * float2(hd.y, hd.z);
            float dd = length(g2 - cc) / 3.5;
            float rd = max(0.018, foot * 0.8);
            res.y = saturate(1.0 - dd / rd) * saturate(1.0 - abs(yd - (P2.y - h)) / 0.04) * distFade;
        }
    }
#endif
    return res;
}

/// Rain streaks and splashes composited onto `hdr` (linear HDR). `uv`: screen position, `depth`: reversed-Z scene depth.
float3 LRainOverlay(float3 hdr, float2 uv, float depth, ConstantBuffer<FrameConstants> frame, float2 res, float t) {
#if RAIN_STREAKS
    float rain = saturate(1.0 - frame.sun.w);
    if (rain < 0.02 || frame.weatherB.w < 0.5 || frame.frameMeta.z > 0.5 || LDimension(frame) != 0u) return hdr;
    float3 vdir = ReconstructWorldDir(uv, frame);
    float sceneT = depth > 0.0001 ? length(ReconstructRelPos(uv, depth, frame)) : 1.0e4;
    float3 camAbs = float3(frame.cameraBlock.xyz) + frame.cameraFrac.xyz;
    float pixAng = 2.0 * frame.camForward.w / res.y;
    float sceneH = depth > 0.0001 ? length(ReconstructRelPos(uv, depth, frame).xz) : 1.0e4;
    float streak = LRainStreaks(frame, camAbs, vdir, sceneH, t, pixAng) * rain;
    float2 sp = 0.0;
    if (depth > 0.0001 && sceneT < 24.0) sp = LRainSplash(frame, camAbs, vdir, sceneT, t, pixAng) * rain;
    if (streak <= 0.002 && sp.x <= 0.002 && sp.y <= 0.002) return hdr;
    LLight key = LKeyLight(frame);
    float3 sky = LSrgbToLinear(frame.fogRGB.rgb);
    float sunF = pow(saturate(dot(vdir, key.dir)), 5.0);
    float3 col = sky * 1.5 + key.color * (0.05 + 0.5 * sunF) + 0.03;   // drops catch the sky, and flash toward the sun
    hdr = lerp(hdr, hdr * 0.93 + col * 0.8, saturate(streak * 0.7));
    hdr += col * (sp.x * 0.55 + sp.y * 1.1);
#endif
    return hdr;
}

// MARK: - Lens droplets

/// One water bead on the lens: a small dome. `p` is the pixel and `c` the bead centre in screen-height units, `r` its radius. Inside the bead the
/// image is flipped and condensed (a ball lens); `off` accumulates where to sample instead, `mask` the dark refractive rim, `shine` the window
/// reflection that sits on the upper left of every real drop.
void LLensBead(float2 p, float2 c, float r, float squash, float aa, inout float2 off, inout float mask, inout float shine) {
    float2 d = (p - c) * float2(1.0, squash);
    float len = length(d);
    if (len > r + aa) return;
    float cover = 1.0 - smoothstep(r - aa, r + aa, len);
    float2 k = d / r;
    float z = sqrt(saturate(1.0 - dot(k, k)));
    float3 n = float3(k, z);
    off += -d * (1.45 * cover);
    mask = max(mask, cover * (0.18 + 0.82 * pow(1.0 - z, 2.2)));
    float3 L = normalize(float3(-0.42, -0.62, 0.66));
    shine = max(shine, cover * (pow(saturate(dot(n, L)), 26.0) + 0.22 * pow(saturate(dot(n, -L * float3(1, 1, -1))), 10.0) * (1.0 - z)));
}

float2 LLensRot(float2 p, float a) { float s = sin(a), c = cos(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }

/// Static beads on a jittered grid. Every cell holds at most one bead, centred well inside the cell and never larger than 30 % of it, so no bead is
/// ever cut off by a cell edge. Beads swell in, sit, then shrink as they evaporate; the grid is rotated per layer so nothing lines up.
void LLensStatic(float2 p, float cellSz, float rMin, float rMax, float density, float rate, float seed, float rot, float t, float aa,
                 inout float2 off, inout float mask, inout float shine) {
    float2 g = LLensRot(p, rot) / cellSz + seed * 13.7;
    float2 cell = floor(g), f = frac(g);
    float3 h = LHash33(float3(cell, seed));
    if (h.x > density) return;
    float3 h2 = LHash33(float3(cell.yx + 5.3, seed + 2.0));
    float ph = frac(t * rate * (0.6 + 0.8 * h2.x) + h.z * 11.0);
    float life = smoothstep(0.0, 0.05, ph) * (1.0 - smoothstep(0.72, 1.0, ph));
    float r = lerp(rMin, rMax, h.y * h.y) * life;
    if (r < aa * 0.6) return;
    float2 c = 0.3 + 0.4 * float2(h2.y, h2.z);
    float2 o = 0.0; float m = 0.0, sh = 0.0;
    LLensBead(f * cellSz, c * cellSz, r, 0.86, aa, o, m, sh);
    // the offset was computed in the rotated frame: rotate it back
    off += LLensRot(o, -rot);
    mask = max(mask, m);
    shine = max(shine, sh);
}

/// Drops that run down the glass and leave a trail. One drop per column: it slides with stop-and-go speed, a thin wet line behind it,
/// and now and then a tiny bead left in the trail.
void LLensRunners(float2 p, float colW, float rMin, float rMax, float density, float speed, float seed, float t, float aa,
                  inout float2 off, inout float mask, inout float shine) {
    float gx = p.x / colW + seed * 7.1;
    float col = floor(gx);
    float3 h = LHash33(float3(col, seed, 3.0));
    if (h.x > density) return;
    float3 h2 = LHash33(float3(col * 1.7, seed + 9.0, 8.0));
    float tau = frac(t * speed * (0.55 + 0.9 * h.y) + h2.x * 13.0);
    // stop-and-go: the monotone sum of a ramp and a slow wobble
    float Y = tau + 0.022 * sin(tau * 31.0 + h2.y * 6.28) + 0.015 * sin(tau * 13.0 + h.z * 6.28);
    float yc = -0.15 + 1.3 * Y;
    float r = lerp(rMin, rMax, h2.z);
    float xc = (col - seed * 7.1 + 0.5 + (h.z - 0.5) * 0.5) * colW;
    xc += sin(yc * 9.0 + h.y * 6.28) * colW * 0.05;
    float trailLen = lerp(0.32, 0.62, h2.y);
    float behind = yc - p.y;                           // > 0 above the drop (it came from there)
    if (behind > 0.0 && behind < trailLen) {
        float fade = 1.0 - smoothstep(0.0, trailLen, behind);
        float wob = sin(p.y * 37.0 + h.x * 20.0) * 0.0012 + sin(p.y * 83.0 + h2.x * 9.0) * 0.0007;
        float w = r * (0.16 + 0.12 * fade) * (0.8 + 0.4 * LNoise3(float3(p.y * 60.0, col, 2.0)));
        float dx = p.x - xc - wob;
        float ln = 1.0 - smoothstep(w * 0.5, w + aa, abs(dx));
        float lm = ln * (0.25 + 0.75 * fade);
        off.x += -dx * lm * 0.9;
        mask = max(mask, 0.14 * lm);
        shine = max(shine, 0.05 * lm * step(0.0, -dx));
        // beads the drop leaves behind, spaced along the trail
        float st = 0.05;
        float sy = p.y / st;
        float sc = floor(sy);
        float3 hb = LHash33(float3(col, sc, seed + 21.0));
        if (hb.x < 0.45 * fade + 0.05) {
            float2 cb = float2(xc + (hb.y - 0.5) * r * 0.9, (sc + 0.3 + 0.4 * hb.z) * st);
            float rb = r * (0.22 + 0.3 * hb.y) * smoothstep(0.0, 0.35, fade + 0.15);
            LLensBead(p, cb, rb, 1.0, aa, off, mask, shine);
        }
    }
    // the drop itself: heavier at the bottom of its run, a little tall
    float grow = smoothstep(0.0, 0.06, tau) * (1.0 - smoothstep(0.92, 1.0, tau));
    LLensBead(p, float2(xc, yc), r * grow, 0.78, aa, off, mask, shine);
}

/// Refracted sample position for drops on the lens. mask: 0 outside a drop, up to 1 at its rim (for shading).
float2 LLensUV(float2 uv, ConstantBuffer<FrameConstants> frame, float aspect, float t, out float mask, out float shine) {
    mask = 0.0; shine = 0.0;
#if LENS_DROPS
    // weatherA.w: wetness left by water (anywhere); weatherB.z: rain film, which only gathers when looking up at the sky
    float wet = max(frame.weatherA.w, frame.weatherB.z * smoothstep(-0.1, 0.4, frame.camForward.y));
    if (wet < 0.01 || frame.frameMeta.z > 0.5) return uv;
    float2 p = float2(uv.x * aspect, uv.y);                      // screen-height units: a drop has the same size at any resolution
    float aa = 1.6 * g_comp.invH;
    float w = saturate(wet * 1.15);
    float2 off = 0.0;
    // fine mist, medium beads, a few large ones, and the runners
    LLensStatic(p, 0.020, 0.0022, 0.0058, 0.55 * w, 0.030, 1.0, 0.31, t, aa, off, mask, shine);
    LLensStatic(p, 0.085, 0.011, 0.024, 0.38 * w, 0.020, 2.0, -0.52, t, aa, off, mask, shine);
    LLensStatic(p, 0.190, 0.026, 0.056, 0.22 * w, 0.014, 3.0, 0.83, t, aa, off, mask, shine);
    LLensRunners(p, 0.115, 0.010, 0.019, 0.55 * w, 0.030, 4.0, t, aa, off, mask, shine);
    LLensRunners(p, 0.185, 0.017, 0.032, 0.38 * w, 0.020, 5.0, t, aa, off, mask, shine);
    return uv + off / float2(aspect, 1.0);
#else
    return uv;
#endif
}

float3 LLensShade(float3 hdr, float mask, float shine, ConstantBuffer<FrameConstants> frame) {
    hdr *= 1.0 - mask * 0.35;
    hdr += hdr * shine * 0.35 + shine * 0.04;
    return hdr;
}

// MARK: - Nether heat shimmer

/// Gentle refraction above glowing lava: the hotter the scene a short way below this pixel, the stronger the wobble.
float2 LHeatShimmer(float2 uv, uint inTex, ConstantBuffer<FrameConstants> frame, float t, float2 res) {
#if NETHER_ATMOSPHERE
    if (LDimension(frame) != 1u) return 0.0;
    float2 px = 1.0 / res;
    float heat = 0.0;
    [unroll]
    for (int k = 1; k <= 3; k++) {
        float2 q = uv + float2(0.0, float(k) * 34.0 * px.y);   // lava lies below the shimmering air
        float3 s = SampleColortex(inTex, q).rgb;
        float hot = saturate((s.r - 2.2) * 0.25) * saturate((s.r - s.b * 2.0) * 0.5);
        heat = max(heat, hot * (1.0 - 0.22 * float(k)));
    }
    if (heat <= 0.001) return 0.0;
    float2 w = float2(sin(uv.y * 90.0 + t * 2.6 + sin(uv.x * 23.0) * 2.0), cos(uv.y * 70.0 - t * 2.1 + uv.x * 19.0));
    return w * px * 3.0 * heat;
#else
    return 0.0;
#endif
}
