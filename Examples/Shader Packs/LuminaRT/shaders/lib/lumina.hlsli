#pragma once
// LuminaRT shared library (original implementation).
// Requires FrameConstants (frame.hlsli) and pack_config.hlsli to be included first.
//
//  * Scene encoding   : pack-drawn pixels are stored as radiance / L_SCENE_K with alpha = L_SCENE_A so the first
//                       composite stage can restore full HDR from the 8-bit scene target. Pixels the pack did not draw
//                       (entities, particles, outlines) keep alpha = 1 and are read as-is.
//  * Atmosphere       : single-scattering Rayleigh + Mie integration used for the sky, aerial perspective and ambient light.
//  * Key light        : sun / moon (Overworld), a fixed cold light in the End.
//  * Ray tracing      : inline DXR helpers that work from pixel shaders (indices travel in FrameConstants.rtOrigin.w).

#ifndef RAIN_DRIPS
#define RAIN_DRIPS 1
#endif
#ifndef NETHER_ATMOSPHERE
#define NETHER_ATMOSPHERE 1
#endif
#ifndef NETHER_EMBERS
#define NETHER_EMBERS 1
#endif
#ifndef RAIN_STREAKS
#define RAIN_STREAKS 1
#endif
#ifndef DUST_MOTES
#define DUST_MOTES 1
#endif
#ifndef DUST_DENSITY
#define DUST_DENSITY 0.7
#endif
#ifndef DUST_SIZE
#define DUST_SIZE 1.0
#endif
#ifndef LEAF_CLUMPS
#define LEAF_CLUMPS 1
#endif

static const float L_PI = 3.14159265;
static const float L_SCENE_K = 4.0;
static const float L_SCENE_A = 0.5;

float3 LSrgbToLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
float3 LLinearToSrgb(float3 c) {
    c = saturate(c);
    return select(c <= 0.0031308, c * 12.92, 1.055 * pow(c, 1.0 / 2.4) - 0.055);
}
float LLuma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

float LHash11(float n) { return frac(sin(n * 127.1) * 43758.5453); }
float LHash21(float2 p) {
    // (the old two-multiply hash left straight lines of correlated values along the lattice, which showed as sheared blocks in the clouds)
    float3 p3 = frac(float3(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return frac((p3.x + p3.y) * p3.z);
}
float3 LHash33(float3 p) {
    p = frac(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return frac((p.xxy + p.yxx) * p.zyx);
}
float LIGN(float2 px, float frameIdx) {
    float2 p = px + frameIdx * float2(5.588238, 5.588238);
    return frac(52.9829189 * frac(dot(p, float2(0.06711056, 0.00583715))));
}

uint LDimension(ConstantBuffer<FrameConstants> frame) { return (uint)(frame.frameMeta.y + 0.5); }

/// World-space view direction through a full-screen-pass pixel (`ndc`: -1..1, y up). Built from the inverse of the frame's own view-projection,
/// which carries the sub-pixel jitter (DLSS Ray Reconstruction) and the nausea / portal warp, so the sky and clouds are sampled at exactly the
/// positions the jittered terrain depth is: a temporal denoiser then sees one consistently jittered image instead of a steady sky under
/// a shaking world.
float3 LViewDir(ConstantBuffer<FrameConstants> frame, float2 ndc) {
    float4 w = mul(frame.invViewProj, float4(ndc, 0.5, 1.0));
    return normalize(w.xyz / w.w);
}

// MARK: - Atmosphere

float2 LRaySphere(float3 ro, float3 rd, float r) {
    float b = dot(ro, rd);
    float c = dot(ro, ro) - r * r;
    float d = b * b - c;
    if (d < 0.0) return float2(-1.0, -1.0);
    d = sqrt(d);
    return float2(-b - d, -b + d);
}

static const float L_RE = 6360e3;
static const float L_RA = 6420e3;
static const float L_HR = 7994.0;
static const float L_HM = 1200.0;
static const float3 L_BETA_R = float3(5.8e-6, 13.5e-6, 33.1e-6);
static const float3 L_BETA_O = float3(0.65e-6, 1.881e-6, 0.085e-6);   // ozone absorption (blue twilight, purple zenith)

/// Single-scattering sky radiance along `rd` for a sun in direction `sd`. Looking below the horizon is clamped to it.
float3 LAtmosphere(float3 rd, float3 sd, int nv, int nl, float aerosol) {
    float3 ro = float3(0.0, L_RE + 60.0, 0.0);
    rd = normalize(float3(rd.x, max(rd.y, 0.004), rd.z));
    float tmax = LRaySphere(ro, rd, L_RA).y;
    float betaM = 21e-6 * aerosol;
    float3 sumR = 0.0, sumM = 0.0, sumMS = 0.0;
    float3 trans = 1.0;   // transmittance from the viewer to the start of the segment
    float mu = dot(rd, sd);
    [loop]
    for (int i = 0; i < nv; i++) {
        // quadratic spacing: dense near the viewer where the air is thick, long reach for horizon rays
        float u0 = float(i) / float(nv), u1 = float(i + 1) / float(nv);
        float t = tmax * 0.5 * (u0 * u0 + u1 * u1);
        float seg = tmax * (u1 * u1 - u0 * u0);
        float3 p = ro + rd * t;
        float h = max(length(p) - L_RE, 0.0);
        float hr = exp(-h / L_HR) * seg;
        float hm = exp(-h / L_HM) * seg;
        float ho = max(0.0, 1.0 - abs(h - 25000.0) / 15000.0) * seg;
        float tl = LRaySphere(p, sd, L_RA).y;
        float sl = tl / float(nl);
        float olR = 0.0, olM = 0.0, olO = 0.0;
        bool blocked = false;
        for (int j = 0; j < nl; j++) {
            float3 pl = p + sd * (sl * (float(j) + 0.5));
            float hl = length(pl) - L_RE;
            if (hl < 0.0) { blocked = true; break; }
            olR += exp(-hl / L_HR) * sl;
            olM += exp(-hl / L_HM) * sl;
            olO += max(0.0, 1.0 - abs(hl - 25000.0) / 15000.0) * sl;
        }
        // Integrate the segment analytically: a horizon segment is optically thick, and charging every sample the segment's whole extinction
        // left the horizon and the distance fog dark and greenish.
        float3 segOD = L_BETA_R * hr + betaM * 1.1 * hm + L_BETA_O * ho;
        float3 segT = exp(-segOD);
        float3 w = trans * (1.0 - segT) / max(segOD, 1e-7);
        if (!blocked) {
            float3 att = w * exp(-(L_BETA_R * olR + betaM * 1.1 * olM + L_BETA_O * olO));
            sumR += hr * att;
            sumM += hm * att;
        }
        sumMS += (L_BETA_R * hr + betaM * hm) * w;
        trans *= segT;
    }
    float g = 0.72;
    float phaseR = 3.0 / (16.0 * L_PI) * (1.0 + mu * mu);
    float phaseM = 3.0 / (8.0 * L_PI) * ((1.0 - g * g) * (1.0 + mu * mu)) / ((2.0 + g * g) * pow(1.0 + g * g - 2.0 * g * mu, 1.5));
    // light scattered more than once: isotropic, sky-blue, follows the sun's height
    float3 ms = sumMS * float3(0.55, 0.78, 1.0) * 0.016 * smoothstep(-0.10, 0.35, sd.y);
    return sumR * L_BETA_R * phaseR + sumM * betaM * phaseM + ms;
}

/// Sun light that reaches the ground after Rayleigh/Mie extinction (orange-red toward the horizon). Not normalised.
float3 LSunTransmittance(float sunY, float aerosol) {
    float y = max(sunY, 0.0);
    float zenithDeg = degrees(acos(saturate(y)));
    float airmass = 1.0 / (y + 0.15 * pow(max(93.885 - zenithDeg, 0.05), -1.253));
    airmass = min(airmass, 26.0);
    float3 tau = (L_BETA_R * L_HR + 21e-6 * aerosol * 1.1 * L_HM + L_BETA_O * 15000.0) * airmass;
    return exp(-tau * 0.62);
}

// MARK: - Light and sky

struct LLight {
    float3 dir;     // direction from the surface toward the light
    float3 color;   // irradiance colour (includes intensity); zero when the light is off
    float  radius;  // tan of the angular radius, used for soft shadow jitter
    float  night;   // 1 when the moon is the key light
};

static const float3 L_END_LIGHT_DIR = float3(-0.6325, 0.4743, 0.6120);   // normalize(-0.65, 0.49, 0.63)
static const float3 L_END_PLANET_DIR = float3(0.1822, 0.2430, 0.9527);

float LMoonIllum(float phase) {
    float p = round(phase) % 8.0;
    // Array layer 0 is the full moon, 4 the new moon.
    float k = abs(p - 4.0) / 4.0;
    return k;
}

float LAerosol(float haze) { return 1.0 + haze * 1.4; }

/// The Nether's biome haze colour (linear): the engine's fog colour per biome (nether wastes red-brown, crimson forest deep red, warped forest
/// teal, soul sand valley blue-green, basalt deltas grey-purple) with its hue kept but lifted into a visible, slightly more saturated range.
float3 LNetherFogColor(ConstantBuffer<FrameConstants> frame) {
    float3 c = LSrgbToLinear(frame.fogRGB.rgb);
    float m = max(max(c.r, c.g), max(c.b, 1e-4));
    float l = LLuma(c);
    c = lerp(float3(l, l, l), c, 1.25);
    return max(c, 0.0) / m * clamp(m * 3.0, 0.06, 0.21);
}

LLight LKeyLight(ConstantBuffer<FrameConstants> frame) {
    LLight l;
    uint dim = LDimension(frame);
    if (dim == 2u) {
        l.dir = L_END_LIGHT_DIR;
        l.color = float3(1.0, 0.92, 0.78) * 2.3;
        l.radius = 0.004;
        l.night = 0.0;
        return l;
    }
    if (dim == 1u) {
        l.dir = float3(0.0, 1.0, 0.0);
        l.color = 0.0;
        l.radius = 0.0;
        l.night = 0.0;
        return l;
    }
    float3 sun = normalize(frame.sun.xyz);
    float3 moon = normalize(frame.moon.xyz);
    float rain = frame.sun.w;   // 1 - rain level
    float aer = LAerosol(float(ATMOSPHERE_HAZE));
    if (sun.y > -0.05) {
        l.dir = sun;
        float3 T = LSunTransmittance(sun.y, aer);
        float horizonFade = smoothstep(-0.05, 0.035, sun.y);
        l.color = T * 3.4 * horizonFade * lerp(0.18, 1.0, rain);
        l.radius = 0.016;
        l.night = 0.0;
    } else {
        l.dir = moon;
        float w = smoothstep(-0.05, -0.20, sun.y);
        float illum = lerp(0.35, 1.0, LMoonIllum(frame.moon.w));
        l.color = float3(0.42, 0.55, 0.95) * 0.20 * illum * w * rain;
        l.radius = 0.02;
        l.night = 1.0;
    }
    return l;
}

float3 LEndStars(float3 d) {
    // Cube-cell star field: one star per cell, hashed position/brightness/temperature.
    float3 p = d * 210.0;
    float3 cell = floor(p);
    float3 f = p - cell;
    float3 h = LHash33(cell);
    float present = step(0.968, h.x);
    float3 centre = 0.25 + 0.5 * LHash33(cell + 17.0);
    float r = length(f - centre);
    float size = lerp(0.10, 0.28, h.y * h.y);
    float s = saturate(1.0 - r / size);
    s = s * s * (3.0 - 2.0 * s);
    float temp = LHash11(h.z * 91.7);
    float3 tint = lerp(float3(1.0, 0.72, 0.5), float3(0.7, 0.82, 1.0), temp);
    float bright = lerp(0.25, 1.6, h.y * h.y * h.y);
    return tint * s * present * bright;
}

float LNoise3(float3 p) {
    float3 i = floor(p), f = frac(p);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = LHash21(i.xy + i.z * 37.7), n100 = LHash21(i.xy + float2(1, 0) + i.z * 37.7);
    float n010 = LHash21(i.xy + float2(0, 1) + i.z * 37.7), n110 = LHash21(i.xy + float2(1, 1) + i.z * 37.7);
    float n001 = LHash21(i.xy + (i.z + 1) * 37.7), n101 = LHash21(i.xy + float2(1, 0) + (i.z + 1) * 37.7);
    float n011 = LHash21(i.xy + float2(0, 1) + (i.z + 1) * 37.7), n111 = LHash21(i.xy + float2(1, 1) + (i.z + 1) * 37.7);
    return lerp(lerp(lerp(n000, n100, f.x), lerp(n010, n110, f.x), f.y),
                lerp(lerp(n001, n101, f.x), lerp(n011, n111, f.x), f.y), f.z);
}

/// Analytic blackbody-like tint for a relativistic accretion disk (t = 0 hot inner ISCO -> 1 cool outer edge).
float3 LDiskColor(float t) {
    float3 hot = float3(1.85, 1.55, 1.15);
    float3 mid = float3(1.25, 0.56, 0.16);
    float3 outer = float3(0.28, 0.055, 0.015);
    return t < 0.35 ? lerp(hot, mid, t / 0.35) : lerp(mid, outer, saturate((t - 0.35) / 0.65));
}

/// Real-time Gargantua-style black hole (James et al. 2015 / Schwarzschild lensing approximation):
/// - Pure shadow inside the critical impact parameter b_c = (3*sqrt(3)/2) * r_s
/// - Thin bright photon ring at the shadow boundary
/// - Tilted accretion disk with Keplerian shear (omega ~ r^-3/2), radial temperature falloff, and relativistic Doppler beaming
/// - Bent upper & lower lensed arches imaging the far side of the disk via closed-form deflection
float4 LEndBlackHole(float3 d, float3 center) {
    float cosA = dot(d, center);
    if (cosA < 0.45) return float4(0.0, 0.0, 0.0, 0.0);

    // Local orthonormal frame around the black hole with a slight cinematic tilt (matches Interstellar).
    float3 worldUp = abs(center.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 right0 = normalize(cross(worldUp, center));
    float3 up0 = cross(center, right0);
    float tilt = 0.24;
    float ct = cos(tilt), st = sin(tilt);
    float3 bx = right0 * ct + up0 * st;
    float3 by = -right0 * st + up0 * ct;

    // Project view direction onto tangent plane (impact parameter coordinates).
    float2 p = float2(dot(d, bx), dot(d, by)) / max(cosA, 0.25);
    float b = length(p);
    const float bShadow = 0.078;          // critical shadow radius
    const float rDiskIn = bShadow * 1.12;
    const float rDiskOut = bShadow * 3.85;
    if (b > rDiskOut * 1.25) return float4(0.0, 0.0, 0.0, 0.0);

    float3 col = float3(0.0, 0.0, 0.0);
    float alpha = 0.0;

    // 1. Equatorial primary accretion disk (seen almost edge-on, inclined ~10 deg).
    const float incl = 0.175;
    float2 pDisk = float2(p.x, p.y / incl);
    float rP = length(pDisk);
    bool inFront = p.y < 0.0;
    if (rP > rDiskIn * 0.92 && rP < rDiskOut) {
        float tR = saturate((rP - rDiskIn) / (rDiskOut - rDiskIn));
        float ang = atan2(pDisk.y, pDisk.x);
        float kepler = ang + 1.8 * pow(max(rP / rDiskIn, 0.5), -1.5);
        float streak = 0.62 + 0.38 * LNoise3(float3(rP * 38.0, kepler * 2.2, 0.7));
        streak *= 0.78 + 0.22 * sin(rP * 190.0 + kepler * 3.0);
        // Relativistic Doppler beaming: approaching side (p.x < 0) brighter & hotter, receding side dimmer & redder.
        float vBeta = 0.42 * pow(max(rP / rDiskIn, 1.0), -0.5) * (-p.x / max(rP, 1e-4));
        float beam = pow(clamp(1.0 + vBeta, 0.35, 1.65), 2.35);
        float radialFade = smoothstep(rDiskIn * 0.92, rDiskIn * 1.08, rP) * (1.0 - smoothstep(0.55, 1.0, tR));
        float dens = radialFade * streak;
        float3 dcol = LDiskColor(saturate(tR - vBeta * 0.22)) * beam * (0.95 + 0.85 * (1.0 - tR));
        // Back half is occluded by the black hole shadow.
        if (inFront || b >= bShadow) {
            col += dcol * dens;
            alpha = saturate(alpha + dens * 0.92);
        }
    }

    // 2. Gravitationally lensed upper & lower arches (far side of the disk bent over/under the shadow).
    if (b >= bShadow * 0.98) {
        // Closed-form Schwarzschild deflection approximation: alpha(b) ~ 2*rs/b + (15*pi/16)*(rs/b)^2
        float rs = bShadow / 2.598;       // r_s = b_c / (3*sqrt(3)/2)
        float u = rs / max(b, bShadow * 0.98);
        float defl = 2.0 * u + 2.945 * u * u;
        float rLensed = b * (1.0 + defl * 0.55);
        float archBand = smoothstep(bShadow * 0.98, bShadow * 1.06, b)
                       * (1.0 - smoothstep(bShadow * 1.18, bShadow * 2.15, b));
        // Arches fade cleanly near the horizontal midline where they merge into the primary disk.
        float archMask = smoothstep(0.05, 0.38, abs(p.y) / max(b, 1e-4)) * archBand;
        if (archMask > 0.002 && rLensed < rDiskOut * 1.15) {
            float tL = saturate((rLensed - bShadow * 1.02) / (rDiskOut * 0.72));
            float angL = atan2(p.y, p.x);
            float streakL = 0.65 + 0.35 * LNoise3(float3(b * 90.0, angL * 3.0, 2.3));
            float vBetaL = 0.38 * pow(max(b / bShadow, 1.0), -0.5) * (-p.x / max(b, 1e-4));
            float beamL = pow(clamp(1.0 + vBetaL, 0.38, 1.6), 2.1);
            float3 lcol = LDiskColor(saturate(tL * 0.85 - vBetaL * 0.2)) * beamL * 1.15;
            float lAlpha = archMask * streakL * (1.0 - tL * 0.75);
            col += lcol * lAlpha * (inFront ? 0.45 : 1.0);
            alpha = saturate(alpha + lAlpha * (inFront ? 0.35 : 0.85));
        }
    }

    // 3. Event horizon shadow & ultra-thin photon ring at b_shadow.
    if (b < bShadow) {
        // Keep the front equatorial disk visible across the middle of the shadow.
        float frontKeep = inFront ? saturate(alpha) : 0.0;
        col *= frontKeep;
        alpha = 1.0;
    }
    float photonRing = exp(-abs(b - bShadow) * 165.0) * (b >= bShadow * 0.96 ? 1.0 : 0.35);
    col += float3(1.5, 1.25, 0.85) * photonRing * 1.35;
    alpha = saturate(alpha + photonRing * 0.75);

    // Subtle soft gravitational glow around the Einstein ring.
    float halo = exp(-max(b - bShadow, 0.0) * 18.0) * smoothstep(bShadow * 0.98, bShadow * 1.12, b);
    col += float3(0.85, 0.50, 0.22) * halo * 0.16;

    return float4(col, alpha);
}

/// Evaluates Saturn-style ring optical depth & icy-gold color at radius `rNorm` (1.0 = planet radius).
/// Includes the C ring, dense B ring, sharp Cassini Division, A ring, Encke Gap, and faint F ring.
float4 LSaturnRing(float rNorm) {
    if (rNorm < 1.24 || rNorm > 2.42) return float4(0.0, 0.0, 0.0, 0.0);
    float ringlets = 0.78 + 0.14 * sin(rNorm * 165.0) + 0.08 * sin(rNorm * 410.0 + 1.3);
    float density = 0.0;
    float3 tint = float3(0.82, 0.75, 0.62);

    // C Ring (inner dusky slate)
    float cRing = smoothstep(1.24, 1.32, rNorm) * (1.0 - smoothstep(1.50, 1.54, rNorm));
    // B Ring (bright dense icy-gold main ring)
    float bRing = smoothstep(1.52, 1.56, rNorm) * (1.0 - smoothstep(1.93, 1.96, rNorm));
    // A Ring (warm cream) with Encke Gap at r ~ 2.24
    float aRing = smoothstep(2.04, 2.08, rNorm) * (1.0 - smoothstep(2.30, 2.34, rNorm));
    float encke = 1.0 - exp(-pow((rNorm - 2.245) / 0.012, 2.0)) * 0.92;
    aRing *= encke;
    // F Ring (thin outer wisp)
    float fRing = exp(-pow((rNorm - 2.385) / 0.012, 2.0)) * 0.45;

    density = cRing * 0.24 + bRing * 0.88 + aRing * 0.56 + fRing;
    tint = lerp(float3(0.46, 0.44, 0.42), float3(0.92, 0.84, 0.68), bRing);
    tint = lerp(tint, float3(0.76, 0.72, 0.64), aRing * 0.75);
    density = saturate(density * ringlets);
    return float4(tint, density);
}

/// The End: deep void with gravitationally lensed stars, a Saturn-style banded gas giant with tilted multi-band
/// rings (Cassini Division + Encke Gap + mutual planet/ring shadows), and an Interstellar-inspired Gargantua black hole.
float3 LEndSky(float3 d, bool withStars, float time) {
    // Orbit Saturn and Gargantua at different speeds in opposite directions on tilted planes.
    float orbitP = time * 0.015;
    float cp = cos(orbitP), sp = sin(orbitP);
    float3 P0 = L_END_PLANET_DIR;
    float3 P = normalize(float3(P0.x * cp - P0.z * sp, P0.y + 0.08 * sin(orbitP * 0.8), P0.x * sp + P0.z * cp));

    float orbitB = -time * 0.007;
    float cb = cos(orbitB), sb = sin(orbitB);
    float3 B0 = normalize(float3(-0.56, 0.30, 0.77));   // Gargantua black hole on a retrograde orbit
    float3 B = normalize(float3(B0.x * cb + B0.y * sb * 0.35 - B0.z * sb * 0.93,
                                B0.y * cb - B0.x * sb * 0.35 + 0.06 * sin(orbitB * 0.9),
                                B0.x * sb * 0.93 + B0.z * cb));
    float3 col = float3(0.0028, 0.0030, 0.0052);

    // Subtle cosmic dust / horizon band.
    float streak = 0.86 + 0.14 * sin(d.y * 140.0 + LNoise3(float3(d.y * 30.0, 0.0, 0.0)) * 5.0);
    float band = exp(-abs(d.y - 0.015) * 14.0) * smoothstep(-0.16, 0.0, d.y);
    col += float3(0.32, 0.28, 0.24) * band * streak * 0.28;

    // Stars with subtle gravitational deflection around the black hole.
    if (withStars) {
        float3 sd = d;
        float bDot = dot(d, B);
        if (bDot > 0.75) {
            float3 off = d - B * bDot;
            float r = length(off);
            const float bS = 0.078;
            if (r > bS * 0.95) {
                float rs = bS / 2.598;
                float defl = 1.6 * (rs / max(r, bS));
                sd = normalize(d - normalize(off + 1e-6) * defl * 0.055);
            }
        }
        float3 st = LEndStars(sd);
        float g = LLuma(st);
        col += (float3(g, g, g) * 0.82 + st * 0.18) * 1.9 * saturate(1.0 - band * 1.5);
    }

    // Gargantua black hole.
    float4 bh = LEndBlackHole(d, B);
    col = lerp(col, bh.rgb, bh.a);

    // Saturn-like ringed gas giant.
    float3 Lp = normalize(float3(0.76, 0.28, -0.22));
    // Tilted planet/ring frame (planet spin axis ~26.7 deg).
    float3 axis = normalize(float3(-0.28, 0.89, 0.36));
    float3 rX = normalize(cross(axis, float3(0.0, 0.0, 1.0) + float3(0.01, 0.0, 0.0)));
    float3 rZ = cross(axis, rX);
    const float R = 0.30;
    float sinR = sin(R);
    float distCenter = 1.0 / sinR;             // planet center distance in units of planet radius = 1.0
    float3 center = P * distCenter;

    // Analytic ray-sphere intersection (planet radius = 1, centered strictly at `center`).
    float bSph = dot(center, d);
    float cSph = dot(center, center) - 1.0;
    float disc = bSph * bSph - cSph;
    bool hitPlanet = disc > 0.0 && bSph > 0.0;
    float tPlanet = hitPlanet ? (bSph - sqrt(max(disc, 0.0))) : 1e9;

    // Analytic ray-plane intersection with the equatorial ring plane (normal = axis).
    float denom = dot(d, axis);
    bool hitRingPlane = abs(denom) > 1e-4;
    float tRing = hitRingPlane ? dot(center, axis) / denom : -1.0;
    float4 ringRes = float4(0.0, 0.0, 0.0, 0.0);
    if (hitRingPlane && tRing > 0.0) {
        float3 hitR = d * tRing - center;
        float rNorm = length(hitR);
        float4 rg = LSaturnRing(rNorm);
        if (rg.a > 0.002) {
            // Planet-on-ring shadow (ray from hitR toward Lp against unit sphere at origin).
            float sb = dot(hitR, Lp);
            float sc = dot(hitR, hitR) - 1.0;
            float sDisc = sb * sb - sc;
            float rShadow = (sb < 0.0 && sDisc > 0.0) ? 0.08 : 1.0;
            // Subtle phase brightening near opposition.
            float phase = 0.85 + 0.25 * saturate(dot(d, Lp) * 0.5 + 0.5);
            ringRes = float4(rg.rgb * rShadow * phase * 0.88, rg.a);
        }
    }

    // Back half of the rings (behind the planet).
    if (ringRes.a > 0.002 && tRing > tPlanet) {
        col = lerp(col, ringRes.rgb, ringRes.a * 0.92);
    }

    if (hitPlanet) {
        float3 pHit = d * tPlanet - center;
        float3 n = normalize(pHit);
        // Planet latitude/longitude in Saturn's tilted frame with slow rotation and turbulent zonal jets.
        float lat = asin(clamp(dot(n, axis), -1.0, 1.0));
        float lon = atan2(dot(n, rZ), dot(n, rX)) + time * 0.025;
        // Multi-octave sheared atmospheric turbulence along zonal bands.
        float swirl = LNoise3(float3(lon * 1.8, lat * 6.5, 0.9)) * 0.50
                    + LNoise3(float3(lon * 4.2 + 2.1, lat * 14.0, 3.3)) * 0.32
                    + LNoise3(float3(lon * 9.0 + 5.7, lat * 28.0, 7.1)) * 0.18;
        float fineTurb = LNoise3(float3(lon * 14.0 + swirl * 1.6, lat * 42.0, 11.4));
        float jetLat = lat + (swirl - 0.5) * 0.055 + (fineTurb - 0.5) * 0.018;

        // Rich Saturn latitude palette: pale cream equator, warm butterscotch/ochre belts, muted slate-blue poles.
        float b1 = sin(jetLat * 22.0);
        float b2 = sin(jetLat * 48.0 + swirl * 2.2);
        float b3 = sin(jetLat * 92.0 - fineTurb * 1.4);
        float bandT = saturate(0.50 + 0.32 * b1 + 0.14 * b2 + 0.06 * b3);
        float3 cEqCream = float3(0.88, 0.79, 0.60);
        float3 cButter = float3(0.74, 0.59, 0.39);
        float3 cCaramel = float3(0.52, 0.38, 0.24);
        float3 cPolar = float3(0.28, 0.32, 0.38);
        float3 albedo = lerp(cButter, cEqCream, smoothstep(0.35, 0.90, bandT));
        albedo = lerp(cCaramel, albedo, smoothstep(0.05, 0.55, bandT));
        // Subtle equatorial bright zone & fine cloud wisps.
        albedo *= 0.92 + 0.14 * smoothstep(0.38, 0.0, abs(lat));
        albedo *= 0.92 + 0.16 * fineTurb;
        // Soft oval storm eddy in the southern hemisphere.
        float dLon = atan2(sin(lon - 1.15), cos(lon - 1.15));
        float storm = exp(-(pow(dLon / 0.22, 2.0) + pow((lat + 0.34) / 0.085, 2.0)));
        albedo = lerp(albedo, float3(0.86, 0.66, 0.46), storm * 0.55);
        // Polar darkening / cool haze.
        albedo = lerp(albedo, cPolar, smoothstep(0.92, 1.42, abs(lat)));

        // Ring-on-planet shadow: trace from pHit toward Lp to the ring plane.
        float pRingShadow = 1.0;
        float sdDen = dot(Lp, axis);
        if (abs(sdDen) > 1e-4) {
            float stP = -dot(pHit, axis) / sdDen;
            if (stP > 0.0) {
                float rSh = length(pHit + Lp * stP);
                pRingShadow = 1.0 - LSaturnRing(rSh).a * 0.86;
            }
        }

        // Lambert + limb darkening + soft atmospheric terminator + Rayleigh limb scattering.
        float ndl = saturate(dot(n, Lp));
        float ndv = saturate(dot(n, -d));
        float limbDark = pow(ndv, 0.32);
        float wrap = smoothstep(-0.18, 0.85, dot(n, Lp));
        // Gentle icy ring-shine on the night hemisphere.
        float3 ringShine = float3(0.28, 0.25, 0.21) * 0.09 * (1.0 - abs(dot(n, axis)));
        float3 body = albedo * limbDark * (0.03 + 0.97 * (ndl * 0.74 + wrap * 0.26) * pRingShadow) + albedo * ringShine;
        float fres = pow(saturate(1.0 - ndv), 3.6);
        body += float3(0.56, 0.64, 0.82) * fres * (0.10 + 0.90 * wrap) * 0.52;
        col = body;
    } else if (dot(d, P) > 0.0) {
        // Soft atmospheric halo just outside the planet limb.
        float ang = acos(clamp(dot(d, P), -1.0, 1.0));
        if (ang > R) {
            col += float3(0.45, 0.50, 0.65) * exp(-(ang - R) * 85.0) * 0.14;
        }
    }

    // Front half of the rings (in front of the planet).
    if (ringRes.a > 0.002 && tRing <= tPlanet) {
        col = lerp(col, ringRes.rgb, ringRes.a * 0.92);
    }

    return col;
}

float3 LEndFog(float3 d) {
    float band = exp(-abs(d.y - 0.02) * 6.0);
    return float3(0.075, 0.068, 0.056) + float3(0.20, 0.18, 0.145) * band * 0.55;
}

/// The Nether "sky": the biome haze colour, brightest at the horizon and falling off toward the bedrock ceiling above
/// (so the glow of the lava sea reads against a dark roof); below the horizon it warms toward the lava light.
float3 LNetherSky(float3 d, ConstantBuffer<FrameConstants> frame) {
#if NETHER_ATMOSPHERE
    float3 c = LNetherFogColor(frame);
    float up = smoothstep(0.0, 0.85, d.y);
    float dn = smoothstep(0.0, 0.7, -d.y);
    float3 sky = c * lerp(1.0, 0.30, up) * (1.0 + 0.45 * dn);
    sky += float3(0.95, 0.34, 0.08) * 0.035 * dn;
    return sky;
#else
    return LSrgbToLinear(frame.fogRGB.rgb);
#endif
}

/// Sky radiance in direction `d` (without sun/moon discs): used by the sky pass, reflections and fog.
float3 LSky(float3 d, ConstantBuffer<FrameConstants> frame, int nv, int nl) {
    uint dim = LDimension(frame);
    if (dim == 2u) return LEndSky(d, false, frame.fog.z);
    if (dim == 1u) return LNetherSky(d, frame);
    float3 sun = normalize(frame.sun.xyz);
    float3 moon = normalize(frame.moon.xyz);
    float aer = LAerosol(float(ATMOSPHERE_HAZE));
    float rain = frame.sun.w;
    float3 col = LAtmosphere(d, sun, nv, nl, aer) * 11.0;
    float illum = lerp(0.35, 1.0, LMoonIllum(frame.moon.w));
    if (moon.y > -0.15) col += LAtmosphere(d, moon, max(4, nv / 2), max(2, nl - 1), aer) * 11.0 * float3(0.35, 0.5, 1.0) * 0.035 * illum;
    col += float3(0.0030, 0.0042, 0.0085);
    float l = LLuma(col);
    col = lerp(float3(l, l * 1.02, l * 1.06) * 0.7, col, lerp(0.35, 1.0, rain));
    col /= 1.0 + 0.3 * LLuma(col);   // soft shoulder: the aureole stays bright without swallowing the frame
    // Vivid cobalt sky on clear days, deep indigo-to-amber gradient at sunset.
    float clearDay = saturate(rain) * smoothstep(-0.05, 0.22, sun.y);
    if (clearDay > 0.001) {
        float zenith = saturate(d.y);
        float3 azureZenith = float3(0.06, 0.30, 1.02);
        float3 skyHorizon = float3(0.42, 0.70, 1.10);
        float3 clearTint = lerp(skyHorizon, azureZenith, pow(zenith, 0.52));
        float lumC = max(LLuma(col), 0.18);
        float3 blueSky = clearTint * lumC * 1.24;
        col = lerp(col, max(col, blueSky), clearDay * (0.58 + 0.30 * zenith));
        float lc = LLuma(col);
        col = lerp(float3(lc, lc, lc), col, 1.0 + 0.42 * clearDay);
    }
    return col;
}

float LRainLevelInv(ConstantBuffer<FrameConstants> frame) { return saturate(frame.sun.w); }

/// Hemispheric ambient light arriving at a surface with normal `n`.
float3 LAmbient(float3 n, ConstantBuffer<FrameConstants> frame, LLight key) {
    uint dim = LDimension(frame);
    if (dim == 2u) {
        float3 c = lerp(float3(0.030, 0.028, 0.034), float3(0.075, 0.07, 0.078), n.y * 0.5 + 0.5);
        c += float3(0.9, 0.85, 0.7) * 0.03 * (0.5 + 0.5 * dot(n, L_END_LIGHT_DIR));
        return c;
    }
    if (dim == 1u) {
#if NETHER_ATMOSPHERE
        // no sky: haze-coloured ambient, darker toward the bedrock ceiling, with the glow of the lava sea lighting undersides
        float3 c = LNetherFogColor(frame) * lerp(0.40, 1.05, 0.5 + 0.5 * n.y) + 0.018;
        c += float3(0.95, 0.34, 0.08) * 0.05 * (0.5 - 0.5 * n.y);
        return c;
#else
        return LSrgbToLinear(frame.fogRGB.rgb) * 0.55 + 0.05;
#endif
    }
    float3 up = LSky(float3(0.0, 1.0, 0.0), frame, 4, 2);
    float3 side = LSky(normalize(float3(n.x, 0.35, n.z) + float3(1e-4, 0.0, 0.0)), frame, 4, 2);
    float horiz = 1.0 - abs(n.y);
    float3 amb = up * (0.5 + 0.5 * n.y) * 0.55 + side * horiz * 0.75;
    // ground bounce: warm light reflected up from lit terrain
    float twil = exp(-pow((normalize(frame.sun.xyz).y + 0.03) * 8.0, 2.0)) * LRainLevelInv(frame);
    amb += float3(0.95, 0.60, 0.46) * 0.16 * twil * (0.6 + 0.4 * horiz) + float3(0.010, 0.013, 0.024);
    float3 bounce = key.color * max(key.dir.y, 0.0) * 0.12 * float3(0.95, 0.85, 0.65) * (0.5 - 0.5 * n.y);
    return amb * 1.0 + bounce;
}

/// Aerial perspective: extinction of `col` over `dist` blocks toward the atmosphere colour in `viewDir` (surface -> far).
/// Underwater in-scatter colour: the engine's (biome) water fog colour lifted toward a clear blue-green by daylight, so the water
/// column is lit by the sky instead of being a dark navy void; it fades to the engine colour at night and in the Nether.
float3 LUnderwaterFog(ConstantBuffer<FrameConstants> frame) {
    float day = smoothstep(-0.12, 0.45, normalize(frame.sun.xyz).y) * lerp(0.55, 1.0, saturate(frame.sun.w));
    float3 clear = float3(0.030, 0.17, 0.24) * (0.22 + 0.78 * day);
    return lerp(frame.fogColor.rgb, clear, 0.65);
}

float3 LApplyFog(float3 col, float dist, float3 viewDir, ConstantBuffer<FrameConstants> frame, float vanillaFog) {
    float3 fogCol;
    float amount;
    if (frame.fogColor.w > 0.5) {
        fogCol = (frame.frameMeta.z > 0.5 && frame.frameMeta.z < 1.5) ? LUnderwaterFog(frame) : frame.fogColor.rgb;
        amount = vanillaFog;
    } else {
        uint dim = LDimension(frame);
        if (dim == 2u) {
            fogCol = LEndFog(viewDir);
            amount = max(vanillaFog, 1.0 - exp(-dist * 0.0042));
        } else if (dim == 1u) {
#if NETHER_ATMOSPHERE
            // thick haze: exponential extinction toward the biome colour, a touch brighter far away (light scattered by the dust)
            fogCol = LNetherSky(viewDir, frame) * (1.0 + 0.35 * saturate(dist / 120.0));
            amount = max(vanillaFog, 1.0 - exp(-dist * 0.016));
#else
            fogCol = LSrgbToLinear(frame.fogRGB.rgb);
            amount = vanillaFog;
#endif
        } else {
            float h = float(ATMOSPHERE_HAZE);
            float dens = 0.0007 + 0.0014 * h + saturate(1.0 - frame.sun.w) * 0.0016;   // rain mist
            amount = max(vanillaFog, 1.0 - exp(-dist * dens));
            fogCol = LSky(float3(viewDir.x, max(viewDir.y, 0.03), viewDir.z), frame, 6, 2);
        }
    }
    return lerp(col, fogCol, saturate(amount));
}

float LVanillaFog(float dist, ConstantBuffer<FrameConstants> frame) {
    if (frame.settings.z < 0.5) return 0.0;
    float f = smoothstep(frame.fog.x, max(frame.fog.y, frame.fog.x + 1.0), dist);
    if (frame.envFog.y > 0.0) f = max(f, saturate((dist - frame.envFog.x) / max(frame.envFog.y - frame.envFog.x, 1e-3)));
    return f;
}

// MARK: - Material classes (table uploaded by the engine; see MaterialClass in Sources/ReCrafted/MaterialTable.swift)

static const uint MAT_STANDARD = 0, MAT_GRASS = 1, MAT_LEAVES = 2, MAT_PLANT = 3, MAT_OBSIDIAN = 4, MAT_METAL = 5, MAT_POLISHED = 6,
                  MAT_GLASS = 7, MAT_ICE = 8, MAT_WATER = 9, MAT_CLOTH = 10, MAT_WOOD = 11, MAT_GRANULAR = 12, MAT_EMISSIVE = 13, MAT_STONE = 14,
                  MAT_TUFT = 15, MAT_TALLGRASS = 16, MAT_SNOW = 17;
bool LIsPlantClass(uint c) { return c == MAT_PLANT || c == MAT_TUFT || c == MAT_TALLGRASS; }

uint LMaterial(ConstantBuffer<FrameConstants> frame, uint layer) {
    uint idx = asuint(frame.frameMeta.w);
    if (idx == 0u || idx > 0xFFFFu || layer >= 0xFFFFu) return MAT_STANDARD;   // 0xFFFF is the entity proxy layer (rtEntities)
    ByteAddressBuffer mt = ResourceDescriptorHeap[idx];
    return mt.Load(layer * 4u);
}

/// Wind displacement direction/amount (-1..1 on both axes) at a world position.
float2 LWind(float3 wpos, float t) {
    float a = sin(t * 1.3 + wpos.x * 0.55 + wpos.z * 0.35);
    float b = sin(t * 2.7 + wpos.z * 1.15 - wpos.x * 0.4);
    float g = 0.6 + 0.4 * sin(t * 0.37 + wpos.x * 0.05);   // slow gusts
    return float2(a * 0.7 + b * 0.3, b * 0.6 - a * 0.2) * g;
}

// MARK: - Inline ray tracing from pixel shaders

bool LRTReady(ConstantBuffer<FrameConstants> frame) {
    return (asuint(frame.rtOrigin.w) & 0xFFFFu) != 0u;
}

struct LRTHit {
    bool   hit;
    float  t;
    float3 normal;
    float3 albedo;
    float  emissive;
    float  skyLight;
    uint   layer;
};

bool LTraceShadow(ConstantBuffer<FrameConstants> frame, float3 relOrigin, float3 dir, float tMax) {
    uint tlasIdx = asuint(frame.rtOrigin.w) & 0xFFFFu;
    RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[tlasIdx];
    RayDesc ray;
    ray.Origin = relOrigin - frame.rtOrigin.xyz;
    ray.Direction = dir;
    ray.TMin = 0.01;
    ray.TMax = tMax;
    RayQuery<RAY_FLAG_FORCE_OPAQUE | RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH | RAY_FLAG_SKIP_CLOSEST_HIT_SHADER> q;
    q.TraceRayInline(tlas, RAY_FLAG_NONE, 0xFF, ray);
    q.Proceed();
    return q.CommittedStatus() == COMMITTED_TRIANGLE_HIT;
}

/// Alpha of the texel a ray hit on a traced quad (same cutoff as the pixel shaders: < 0.5 is see-through), plus tint and class.
bool LHitTexel(ConstantBuffer<FrameConstants> frame, inout RayQuery<RAY_FLAG_FORCE_OPAQUE> q, uint metaIdx, uint blockTex,
               out float4 tx, out float3 tint, out uint cls) {
    uint prim = q.CommittedPrimitiveIndex();
    StructuredBuffer<uint4> metaBuf = ResourceDescriptorHeap[metaIdx];
    // With capabilities.rtEntities the TLAS has a second instance (entity proxy quads). Its InstanceID is the offset of its
    // metadata in the same buffer, so the quad's record is always at (PrimitiveIndex >> 1) + InstanceID. Entity records carry layer
    // 0xFFFF: opaque, untextured, tinted by the entity's lit colour.
    uint4 meta = metaBuf[(prim >> 1) + q.CommittedInstanceID()];
    uint layer = meta.z & 0xFFFFu;
    if (layer == 0xFFFFu) {
        cls = MAT_STANDARD;
        tx = float4(0.5, 0.5, 0.5, 1.0);
        tint = pow(float3((meta.y >> 16) & 255u, (meta.y >> 8) & 255u, meta.y & 255u) / 255.0, 2.2);
        return true;
    }
    cls = LMaterial(frame, layer);
    float2 bary = q.CommittedTriangleBarycentrics();
    float2 uv1 = (prim & 1u) == 0u ? float2(1, 0) : float2(1, 1);
    float2 uv2 = (prim & 1u) == 0u ? float2(1, 1) : float2(0, 1);
    float2 qf = bary.x * uv1 + bary.y * uv2;
    float2 r0 = float2(meta.w & 255u, (meta.w >> 8) & 255u);
    float2 r1 = float2((meta.w >> 16) & 255u, (meta.w >> 24) & 255u);
    float2 texUV = (r0 + (r1 - r0) * qf) / 16.0;
    Texture2DArray<float4> atlas = ResourceDescriptorHeap[blockTex];
    tx = atlas.SampleLevel(g_pointWrap, float3(saturate(texUV), float(layer)), 0.0);
    tint = pow(float3((meta.y >> 16) & 255u, (meta.y >> 8) & 255u, meta.y & 255u) / 255.0, 2.2);
    return true;
}

/// Closest hit with surface data from the per-quad metadata. `blockTex` is the heap index of the block atlas (0 = flat colour).
LRTHit LTraceClosest(ConstantBuffer<FrameConstants> frame, float3 relOrigin, float3 dir, float tMax, uint blockTex) {
    LRTHit r;
    r.hit = false; r.t = tMax; r.normal = float3(0, 1, 0); r.albedo = 0.0; r.emissive = 0.0; r.skyLight = 1.0; r.layer = 0u;
    uint pk = asuint(frame.rtOrigin.w);
    uint tlasIdx = pk & 0xFFFFu, metaIdx = pk >> 16;
    RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[tlasIdx];
    float3 o = relOrigin - frame.rtOrigin.xyz;
    float acc = 0.0, tLeft = tMax;
    [loop]
    for (int it = 0; it < 4; it++) {
        RayDesc ray;
        ray.Origin = o; ray.Direction = dir; ray.TMin = 0.02; ray.TMax = tLeft;
        RayQuery<RAY_FLAG_FORCE_OPAQUE> q;
        q.TraceRayInline(tlas, RAY_FLAG_NONE, 0xFF, ray);
        q.Proceed();
        if (q.CommittedStatus() != COMMITTED_TRIANGLE_HIT) return r;
        float th = q.CommittedRayT();
        if (metaIdx == 0u) { r.hit = true; r.t = acc + th; r.albedo = 0.4; return r; }
        float4 tx; float3 tint; uint cls;
        LHitTexel(frame, q, metaIdx, blockTex, tx, tint, cls);
        bool skip = (cls == MAT_WATER) || (cls == MAT_GLASS) || (tx.a < 0.5);
        if (skip) {
            o += dir * (th + 0.02);
            acc += th + 0.02;
            tLeft -= th + 0.02;
            if (tLeft <= 0.05) return r;
            continue;
        }
        uint prim = q.CommittedPrimitiveIndex();
        StructuredBuffer<uint4> metaBuf = ResourceDescriptorHeap[metaIdx];
        uint4 meta = metaBuf[(prim >> 1) + q.CommittedInstanceID()];
        float3 nrm = float3(meta.x & 1023u, (meta.x >> 10) & 1023u, (meta.x >> 20) & 1023u) / 1023.0 * 2.0 - 1.0;
        float nl2 = dot(nrm, nrm);
        r.normal = nl2 > 1e-5 ? nrm * rsqrt(nl2) : float3(0, 1, 0);
        if (dot(r.normal, -dir) < 0.0) r.normal = -r.normal;
        r.hit = true;
        r.t = acc + th;
        r.emissive = float((meta.y >> 24) & 255u) / 255.0;
        r.layer = meta.z & 0xFFFFu;
        r.skyLight = float((meta.z >> 16) & 255u) / 255.0;
        r.albedo = tx.rgb * tint;
        return r;
    }
    return r;
}

/// Orthonormal basis around `n` and a direction inside a cone / cosine hemisphere.
void LBasis(float3 n, out float3 t, out float3 b) {
    float3 up = abs(n.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0);
    t = normalize(cross(up, n));
    b = cross(n, t);
}
float3 LConeDir(float3 axis, float tanRadius, float2 xi) {
    float3 t, b;
    LBasis(axis, t, b);
    float a = 6.2831853 * xi.x;
    float r = sqrt(xi.y) * tanRadius;
    return normalize(axis + (t * cos(a) + b * sin(a)) * r);
}
float3 LCosineDir(float3 n, float2 xi) {
    float3 t, b;
    LBasis(n, t, b);
    float r = sqrt(xi.x), a = 6.2831853 * xi.y;
    return normalize(t * (r * cos(a)) + b * (r * sin(a)) + n * sqrt(saturate(1.0 - xi.x)));
}

/// Cheap lighting of a ray hit (for reflections): sky ambient, unshadowed key light scaled by its sky exposure.
float3 LShadeHit(LRTHit h, ConstantBuffer<FrameConstants> frame, LLight key, float3 ambient) {
    float ndl = saturate(dot(h.normal, key.dir));
    float sk = h.skyLight;
    float3 lit = ambient * (0.25 + 0.75 * sk * sk) + key.color * ndl * smoothstep(0.2, 0.9, sk) * 0.85;
    float3 ec = h.albedo / max(max(h.albedo.r, max(h.albedo.g, h.albedo.b)), 0.05);   // each source glows in its own colour (lava, glowstone, soul fire)
    lit += lerp(float3(1.0, 0.62, 0.28), ec, 0.7) * h.emissive * 2.2;
    return h.albedo * lit;
}



/// Shadow ray with per-texel alpha testing: transparent texels of any cutout block (grass, ferns, flowers, saplings, vines, crops,
/// fences, panes, ladders, torches, leaves...) let the ray through. Solid texels block; foliage only partly (thin, tinted by the leaf),
/// glass transmits with its colour, water absorbs a little. Returns RGB transmittance in [0,1].
float3 LShadowTransmit(ConstantBuffer<FrameConstants> frame, float3 relOrigin, float3 dir, float tMax, uint blockTex) {
    uint pk = asuint(frame.rtOrigin.w);
    uint tlasIdx = pk & 0xFFFFu, metaIdx = pk >> 16;
    RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[tlasIdx];
    float3 trans = 1.0;
    float3 o = relOrigin - frame.rtOrigin.xyz;
    float tLeft = tMax;
    [loop]
    for (int it = 0; it < 5; it++) {
        RayDesc ray;
        ray.Origin = o; ray.Direction = dir; ray.TMin = 0.01; ray.TMax = tLeft;
        RayQuery<RAY_FLAG_FORCE_OPAQUE> q;
        q.TraceRayInline(tlas, RAY_FLAG_NONE, 0xFF, ray);
        q.Proceed();
        if (q.CommittedStatus() != COMMITTED_TRIANGLE_HIT) break;
        float th = q.CommittedRayT();
        if (metaIdx == 0u || blockTex == 0u) return 0.0;
        float4 tx; float3 tint; uint cls;
        LHitTexel(frame, q, metaIdx, blockTex, tx, tint, cls);
        if (cls == MAT_GLASS) {
            // clear glass lets the sun through, stained glass tints it; opaque frame texels cast a real shadow
            float3 gc = saturate(tx.rgb * tint * 1.7);
            trans *= (tx.a > 0.85) ? gc * 0.25 : lerp(float3(1, 1, 1), gc, saturate(tx.a * 1.1));
        } else if (cls == MAT_WATER) {
            trans *= float3(0.62, 0.78, 0.88);
        } else if (tx.a < 0.5) {
            // transparent texel: nothing here
        } else if (cls == MAT_LEAVES) {
            trans *= saturate(tx.rgb * tint * 3.0 + 0.05) * 0.46;       // light filtered through a leaf: green, partial
        } else if (LIsPlantClass(cls)) {
            trans *= saturate(tx.rgb * tint * 2.6 + 0.08) * 0.62;        // thin stems and blades: faint shadow
        } else {
            return 0.0;
        }
        if (dot(trans, 1.0) < 0.01) return 0.0;
        o += dir * (th + 0.02);
        tLeft -= th + 0.02;
        if (tLeft <= 0.05) break;
    }
    return trans;
}

/// Short occlusion probe for contact AO: alpha-tested like the shadow rays, foliage occludes only weakly.
/// Returns occlusion in [0,1] (distance weighted).
float LOcclusionRay(ConstantBuffer<FrameConstants> frame, float3 relOrigin, float3 dir, float tMax, uint blockTex) {
    uint pk = asuint(frame.rtOrigin.w);
    uint tlasIdx = pk & 0xFFFFu, metaIdx = pk >> 16;
    RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[tlasIdx];
    float3 o = relOrigin - frame.rtOrigin.xyz;
    float acc = 0.0, tLeft = tMax;
    float occ = 0.0;
    [loop]
    for (int it = 0; it < 3; it++) {
        RayDesc ray;
        ray.Origin = o; ray.Direction = dir; ray.TMin = 0.01; ray.TMax = tLeft;
        RayQuery<RAY_FLAG_FORCE_OPAQUE> q;
        q.TraceRayInline(tlas, RAY_FLAG_NONE, 0xFF, ray);
        q.Proceed();
        if (q.CommittedStatus() != COMMITTED_TRIANGLE_HIT) break;
        float th = q.CommittedRayT();
        if (metaIdx == 0u || blockTex == 0u) return 1.0;
        float4 tx; float3 tint; uint cls;
        LHitTexel(frame, q, metaIdx, blockTex, tx, tint, cls);
        float w = 1.0;
        if (cls == MAT_GLASS || cls == MAT_WATER) w = 0.0;
        else if (tx.a < 0.5) w = 0.0;
        else if (cls == MAT_LEAVES || LIsPlantClass(cls)) w = 0.3;
        if (w > 0.0) { occ = max(occ, w * saturate(1.0 - (acc + th) / tMax)); if (w >= 1.0) break; }
        o += dir * (th + 0.02);
        acc += th + 0.02;
        tLeft -= th + 0.02;
        if (tLeft <= 0.05) break;
    }
    return occ;
}

/// Expanding rain-drop rings: returns the surface slope they add (two overlapping drop cycles per cell).
float2 LRainRipple(float2 p, float t) {
    float2 g = p * 2.2;
    float2 cell = floor(g), f = frac(g);
    float2 acc = 0.0;
    [unroll]
    for (int j = 0; j < 2; j++) {
        float h = LHash21(cell + float(j) * 17.3);
        float2 c = 0.2 + 0.6 * float2(LHash21(cell + float(j) * 3.1 + 1.7), LHash21(cell.yx + float(j) * 5.3 + 2.9));
        float ph = frac(t * 0.85 + h);
        float2 d = f - c;
        float r = length(d);
        float front = ph * 0.55;
        float ring = sin((r - front) * 42.0) * exp(-abs(r - front) * 16.0) * (1.0 - ph) * step(r, 0.62);
        acc += d / (r + 1e-3) * ring;
    }
    return acc * 0.30;
}

float LRainLevel(ConstantBuffer<FrameConstants> frame) { return saturate(1.0 - frame.sun.w); }

/// Rain-landing height of the column holding `xz` (absolute world coordinates; frame.weatherA is the engine's heightmap, only live while it
/// rains and the pack draws the rain). Returns false where nothing precipitates (desert, snow columns); outside the window or without data
/// the sky counts as open.
bool LRainColumn(ConstantBuffer<FrameConstants> frame, float2 xz, out float h) {
    h = -1000.0;
    uint idx = asuint(frame.weatherA.x);
    if (idx == 0u) return true;
    int2 o = int2(asint(frame.weatherA.y), asint(frame.weatherA.z));
    int2 c = int2(floor(xz));
    int2 rel = c - o;
    if (any(rel < 0) || any(rel >= 64)) return true;
    ByteAddressBuffer hm = ResourceDescriptorHeap[idx];
    uint v = hm.Load(((c.x & 63) + ((c.y & 63) << 6)) * 4);
    h = float(int(v >> 2) - 1024);
    return (v & 3u) == 1u;
}

/// 0..1: how much rain reaches the surface point `wp` (face normal `N`). Uses the rain heightmap when the engine provides one (a vertical face
/// is wet when the column in front of it is open above this height), else the vertex sky light.
float LRainExposure(ConstantBuffer<FrameConstants> frame, float3 wp, float3 N, float skyLight) {
    float lightExp = smoothstep(0.86, 0.97, skyLight);
    if (asuint(frame.weatherA.x) == 0u) return lightExp;
    float h;
    float2 xz = wp.xz + N.xz * 0.35;
    bool rainy = LRainColumn(frame, xz, h);
    return rainy ? smoothstep(h - 0.3, h + 0.2, wp.y + 0.05) : 0.0;
}

/// Rain drops that land on a vertical slick face and run down it. Returns (normal offset xyz, wet mask); `bead` is the part of the mask that
/// is a gathered drop (a lens: dark, refractive), the rest being the thin wet trail and tiny static droplets. `wet` (0..1) thins the drops
/// out as the surface dries. Runners follow irregular paths x(y), move in stop-and-go falls and leave a trail behind them.
float4 LRainDrips(float3 wp, float3 N, float t, float wet, out float bead) {
    float3 th = normalize(cross(N, float3(0, 1, 0)) + float3(1e-4, 0, 0));
    float u = dot(wp, th);
    float v = wp.y;
    float beadAcc = 0.0, trailAcc = 0.0;
    float2 nOff = 0.0;
    [unroll]
    for (int L = 0; L < 2; L++) {
        float cw = L == 0 ? 0.24 : 0.37;
        float col = floor(u / cw);
        float3 h = LHash33(float3(col, float(L) * 13.0 + 1.0, floor(v / 24.0)));
        if (h.x > 0.85 * saturate(wet * 1.3)) continue;               // fewer runners while the surface dries
        float period = (L == 0 ? 2.6 : 3.9) * (0.8 + 0.5 * h.y);
        float spd = 0.10 + 0.10 * h.z;
        float fall = spd * (t + 0.95 * sin(t * 1.3 + h.y * 31.0) / 1.3);   // stop-and-go: the drop nearly halts, then lurches on
        float w = frac((v + fall) / period + h.z * 7.0);              // 0 at the head, growing upward along the run
        float vh = w * period;                                        // height above the bead
        // irregular path: x depends on the height only, so the trail follows the very path the bead took
        float vabs = v + fall;
        float path = 0.03 * sin(vabs * 6.1 + h.y * 40.0) + 0.02 * sin(vabs * 15.7 + h.z * 23.0) + (h.y - 0.5) * 0.04;
        float lx = (frac(u / cw) - 0.5 + 0.0) * cw - path;
        float rad = 0.05 + 0.03 * h.z;
        float vs = vh > 0.5 * period ? vh - period : vh;              // signed height above the bead
        float2 q = float2(lx / (rad * 0.8), vs / (rad * 1.5));
        float b = smoothstep(1.0, 0.35, length(q));
        float trailLen = 0.9 + 1.2 * h.y;
        float tw = 0.010 + 0.005 * sin(vabs * 31.0 + h.z * 9.0);
        float tr = vh > 0.0 && vh < trailLen ? smoothstep(tw, 0.0, abs(lx)) * (1.0 - vh / trailLen) * smoothstep(0.0, 0.05, vh) : 0.0;
        beadAcc = max(beadAcc, b);
        trailAcc = max(trailAcc, tr);
        nOff += float2(-q.x * 0.9, -q.y * 0.6) * b;
    }
    // tiny static droplets that dot the whole face
    float2 g = float2(u * 13.0, v * 13.0);
    float2 cell = floor(g);
    float hh = LHash21(cell + 5.1);
    float2 fc = frac(g) - 0.5 - (float2(LHash21(cell + 1.3), LHash21(cell + 7.7)) - 0.5) * 0.5;
    float micro = step(1.0 - 0.18 * saturate(wet * 1.2), hh) * smoothstep(0.30, 0.10, length(fc));
    bead = saturate(max(beadAcc, micro * 0.8));
    float mask = saturate(max(bead, trailAcc));
    float3 off = th * nOff.x + float3(0, nOff.y, 0) + th * (fc.x * -1.2 * micro);
    return float4(off, mask);
}

/// Slope added by recent water disturbances (player splashes, wading rings): expanding, damped rings from FrameConstants.waterEvents.
float2 LWaterEvents(ConstantBuffer<FrameConstants> frame, float2 xz, float t) {
    float2 acc = 0.0;
    [unroll]
    for (int e = 0; e < 12; e++) {
        float4 ev = frame.waterEvents[e];
        if (ev.w <= 0.0) continue;
        float age = t - ev.z;
        if (age < 0.0 || age > 6.5) continue;
        float2 d2 = xz - ev.xy;
        float d = length(d2);
        float R = age * 2.3 + 0.12;
        float w = d - R;
        float env = ev.w * exp(-age * 0.75);
        // two trailing crests behind the front, widening and fading as the ring grows
        float ring = exp(-w * w * (5.0 / (1.0 + age * 0.4))) * cos(w * 8.5) * 0.75;
        acc += (d2 / (d + 1e-3)) * ring * env;
    }
    return acc * 1.3;
}

/// True when a solid block (not leaves, plants, glass or water, and not a transparent texel) lies along the ray within `tMax`.
/// Used to decide whether a point is enclosed (a room or cave) rather than under open sky or a canopy.
bool LSolidAlong(ConstantBuffer<FrameConstants> frame, float3 relOrigin, float3 dir, float tMax, uint blockTex) {
    uint pk = asuint(frame.rtOrigin.w);
    uint tlasIdx = pk & 0xFFFFu, metaIdx = pk >> 16;
    if (metaIdx == 0u || blockTex == 0u) return false;
    RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[tlasIdx];
    float3 o = relOrigin - frame.rtOrigin.xyz;
    float tLeft = tMax;
    [loop]
    for (int it = 0; it < 5; it++) {
        RayDesc ray;
        ray.Origin = o; ray.Direction = dir; ray.TMin = 0.02; ray.TMax = tLeft;
        RayQuery<RAY_FLAG_FORCE_OPAQUE> q;
        q.TraceRayInline(tlas, RAY_FLAG_NONE, 0xFF, ray);
        q.Proceed();
        if (q.CommittedStatus() != COMMITTED_TRIANGLE_HIT) return false;
        float th = q.CommittedRayT();
        float4 tx; float3 tint; uint cls;
        LHitTexel(frame, q, metaIdx, blockTex, tx, tint, cls);
        bool open = (cls == MAT_LEAVES) || LIsPlantClass(cls) || (cls == MAT_GLASS) || (cls == MAT_WATER) || (tx.a < 0.5);
        if (!open) return true;
        o += dir * (th + 0.02);
        tLeft -= th + 0.02;
        if (tLeft <= 0.05) return false;
    }
    return false;
}

/// 0 under open sky (or only leaves, plants, glass, water above), up to 1 when solid blocks cover the overhead hemisphere:
/// five probes (straight up and four 35 degrees off vertical). A room lit through a roof hole or window and a cave mouth read as enclosed.
float LEnclosure(ConstantBuffer<FrameConstants> frame, float3 p, uint blockTex) {
    const float s = 0.574, c = 0.819;   // sin/cos of 35 degrees
    // Cheap early-out for open air: two opposite tilted probes both escaping means no roof around this point.
    bool a = LSolidAlong(frame, p, float3(s, c, 0), 30.0, blockTex);
    bool b = LSolidAlong(frame, p, float3(-s, c, 0), 30.0, blockTex);
    if (!a && !b) {
        bool c2 = LSolidAlong(frame, p, float3(0, c, s), 30.0, blockTex);
        if (!c2) return 0.0;
        float n2 = 1.0 + (LSolidAlong(frame, p, float3(0, c, -s), 30.0, blockTex) ? 1.0 : 0.0);
        return n2 / 5.0;
    }
    float n = (a ? 1.0 : 0.0) + (b ? 1.0 : 0.0);
    n += LSolidAlong(frame, p, float3(0, 1, 0), 30.0, blockTex) ? 1.0 : 0.0;
    n += LSolidAlong(frame, p, float3(0, c, s), 30.0, blockTex) ? 1.0 : 0.0;
    n += LSolidAlong(frame, p, float3(0, c, -s), 30.0, blockTex) ? 1.0 : 0.0;
    return n / 5.0;
}

/// Smoothed surface wetness 0..1 from the engine (rises with rain, dries slowly after it stops).
float LWetness(ConstantBuffer<FrameConstants> frame) { return saturate(frame.frameMeta.x); }
