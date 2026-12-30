#pragma once
// LuminaRT End sky (original implementation). Included by lumina.hlsli, which provides the hashes, LNoise3 and L_END_LIGHT_DIR.
//
// The player floats just above the ring plane of a giant planet: the rings run out to a razor edge that cuts across the planet, ringlets
// sweep past underneath, and a black hole sitting in the key light's direction lights the whole scene.

static const float L_END_DIST = 1.8;        // viewer distance from the planet centre, in planet radii (33 degrees of angular radius)
static const float L_END_RING_TILT = 0.30;  // roll of the ring edge against the horizon
static const float L_END_RING_LIFT = 0.013; // how far above the ring plane the viewer floats
static const float L_END_BH_DIST = 30.0;    // black hole distance in Schwarzschild radii (shadow about 5 degrees)

float3 LEndStars(float3 d, float pixAng) {
    // Cube-cell star field: one star per cell, hashed position/brightness/temperature.
    float3 p = d * 210.0;
    float3 cell = floor(p);
    float3 f = p - cell;
    float3 h = LHash33(cell);
    float present = step(0.962, h.x);
    float3 centre = 0.25 + 0.5 * LHash33(cell + 17.0);
    float r = length(f - centre);
    float size = lerp(0.09, 0.24, h.y * h.y);
    // a star thinner than a pixel flashes on and off as the camera moves: widen it to a pixel and dim it by the area it gained
    float wide = clamp(pixAng * 210.0, size, 0.25);
    float s = saturate(1.0 - r / wide);
    s = s * s * (3.0 - 2.0 * s);
    float temp = LHash11(h.z * 91.7);
    float3 tint = lerp(float3(1.0, 0.76, 0.56), float3(0.72, 0.83, 1.0), temp);
    float bright = lerp(0.12, 1.5, h.y * h.y * h.y * h.y);
    return tint * s * present * bright * (size * size) / (wide * wide);
}

float LNoise1(float x) {
    float i = floor(x), f = x - i;
    f = f * f * (3.0 - 2.0 * f);
    return lerp(LHash21(float2(i, 7.31)), LHash21(float2(i + 1.0, 7.31)), f);
}

/// One octave of ringlet noise, faded to its mean once a ringlet gets thinner than the pixel (`fp` = pixel footprint in planet radii).
float LRinglet(float r, float freq, float fp) {
    float w = saturate(1.6 - freq * fp * 2.0);
    return w > 0.0 ? lerp(0.5, LNoise1(r * freq), w) : 0.5;
}

/// Ring optical density (0..1) and colour at radius `r` (planet radius = 1).
float4 LEndRing(float r, float fp) {
    if (r < 1.22 || r > 2.60) return float4(0.0, 0.0, 0.0, 0.0);
    float e = max(fp, 0.0015);
    float cRing = smoothstep(1.23, 1.30, r) * (1.0 - smoothstep(1.50 - e, 1.53 + e, r));
    float bRing = smoothstep(1.52 - e, 1.57 + e, r) * (1.0 - smoothstep(1.935 - e, 1.955 + e, r));
    float cassini = smoothstep(1.93, 1.96, r) * (1.0 - smoothstep(2.015, 2.035, r));
    float aRing = smoothstep(2.02 - e, 2.035 + e, r) * (1.0 - smoothstep(2.265 - e, 2.28 + e, r));
    aRing *= 1.0 - 0.9 * (1.0 - smoothstep(0.004, 0.006 + e, abs(r - 2.212)));
    float fRing = exp(-pow((r - 2.335) / max(0.008, fp), 2.0));
    float dust = smoothstep(2.30, 2.38, r) * (1.0 - smoothstep(2.42, 2.60, r));

    float broad = LRinglet(r, 23.0, fp);
    float mid = LRinglet(r + 3.1, 83.0, fp);
    float fine = LRinglet(r + 7.7, 311.0, fp);
    float hair = LRinglet(r + 1.9, 1187.0, fp);
    float grain = LRinglet(r + 5.3, 4603.0, fp);
    float structure = (broad - 0.5) * 0.75 + (mid - 0.5) * 0.85 + (fine - 0.5) * 0.80 + (hair - 0.5) * 0.60 + (grain - 0.5) * 0.35;

    float density = cRing * 0.20 + bRing * 0.80 + cassini * 0.07 + aRing * 0.55 + fRing * 0.55 + dust * 0.035;
    density = saturate(density * saturate(1.0 + structure * 1.9));

    float3 tint = lerp(float3(0.50, 0.37, 0.24), float3(0.93, 0.79, 0.57), smoothstep(0.25, 0.75, broad));
    tint = lerp(tint, float3(1.0, 0.93, 0.79), smoothstep(0.55, 0.90, mid) * bRing);
    tint = lerp(tint, float3(0.55, 0.53, 0.54), saturate(cRing + cassini));
    tint = lerp(tint, float3(0.74, 0.72, 0.72), aRing * 0.75);
    tint *= 0.68 + 0.52 * hair + 0.24 * (mid - 0.3);
    return float4(tint, density);
}

float3 LEndDiskColor(float t) {
    float3 core = float3(1.55, 1.50, 1.55);
    float3 gold = float3(1.30, 0.86, 0.46);
    float3 amber = float3(0.62, 0.24, 0.07);
    float3 rust = float3(0.14, 0.035, 0.012);
    if (t < 0.18) return lerp(core, gold, t / 0.18);
    return t < 0.55 ? lerp(gold, amber, (t - 0.18) / 0.37) : lerp(amber, rust, saturate((t - 0.55) / 0.45));
}

/// Black hole in direction `B`: light paths are integrated through Schwarzschild space (units of the horizon radius), so the far side of
/// the thin accretion disk arches over and under the shadow by itself. Returns the disk light; `trans` is how much background survives and
/// `bent` the direction that background is seen in.
float3 LEndBlackHole(float3 d, float3 B, float3 diskN, float time, out float trans, out float3 bent) {
    trans = 1.0;
    bent = d;
    float cosA = dot(d, B);
    if (cosA < 0.86) return float3(0.0, 0.0, 0.0);

    float3 p = -B * L_END_BH_DIST;
    float tc = -dot(p, d);
    float impact = length(p + d * tc);
    const float bound = 15.0;
    if (impact >= bound) return float3(0.0, 0.0, 0.0);
    p += d * (tc - sqrt(bound * bound - impact * impact));
    float3 v = d;
    float3 h = cross(p, v);
    float h2 = dot(h, h);
    float3 col = 0.0;
    bool swallowed = false;

    [loop]
    for (int i = 0; i < 80; i++) {
        float r2 = dot(p, p);
        float r = sqrt(r2);
        if (r < 1.02) { swallowed = true; break; }
        if (r > bound + 0.5 && dot(p, v) > 0.0) break;
        float dt = clamp(0.13 * r, 0.06, 2.2);
        v -= p * (1.5 * h2 / (r2 * r2 * r)) * dt;
        float3 next = p + v * dt;
        float s0 = dot(p, diskN), s1 = dot(next, diskN);
        if (s0 * s1 < 0.0) {
            float3 x = lerp(p, next, s0 / (s0 - s1));
            float rad = length(x);
            if (rad > 2.7 && rad < 13.0) {
                float3 ax = normalize(cross(diskN, float3(0.0, 0.0, 1.0)));
                float3 ay = cross(diskN, ax);
                float ang = atan2(dot(x, ay), dot(x, ax)) - time * 1.3 * pow(3.0 / rad, 1.5) + log(rad) * 2.6;
                float3 swirl = float3(cos(ang), sin(ang), 0.0);
                float n = LNoise3(swirl * 1.7 + float3(0.0, 0.0, rad * 2.1)) * 0.50
                        + LNoise3(swirl * 3.1 + float3(5.0, 2.0, rad * 6.5)) * 0.32
                        + LNoise3(swirl * 5.0 + float3(1.0, 9.0, rad * 17.0)) * 0.18;
                float streak = smoothstep(0.22, 0.78, n);
                // relativistic beaming: the side turning toward the viewer is brighter and hotter
                float beta = sqrt(0.5 / (rad - 1.0));
                float g = sqrt(1.0 - beta * beta) / (1.0 - beta * dot(normalize(cross(diskN, x)), -normalize(v)));
                float boost = pow(g, 2.2);
                float t = saturate((rad - 2.9) / 9.5 - (g - 1.0) * 0.22);
                float edge = smoothstep(2.7, 3.2, rad) * (1.0 - smoothstep(8.5, 13.0, rad));
                float a = saturate(edge * (0.25 + 0.75 * streak));
                // light that has wound round the hole (critical impact parameter 2.6) forms rings far thinner than a pixel, which
                // show as sparkling dots: fade them out
                float turned = 1.0 - smoothstep(0.1, 0.6, dot(normalize(v), d));
                a *= lerp(1.0, smoothstep(0.03, 0.30, abs(impact - 2.598)), turned);
                col += trans * LEndDiskColor(t) * a * boost * (0.40 + 1.30 * streak) * (0.55 + 5.0 / rad);
                trans *= 1.0 - a * 0.92;
            }
        }
        p = next;
    }
    if (swallowed || length(p) < 3.0) {
        trans = 0.0;
    } else {
        bent = normalize(lerp(normalize(v), d, smoothstep(8.0, bound, impact)));
    }
    return col;
}

/// The End: black void with lensed stars, the black hole that lights it, and the ringed giant seen from inside its ring plane.
float3 LEndSky(float3 d, bool withStars, float time, float pixAng) {
    float3 L = L_END_LIGHT_DIR;

    // The planet swings slowly about its resting place (west-north-west, in view from the arrival platform).
    float az = -2.02 + 0.30 * sin(time * 0.0087);
    float3 P = normalize(float3(sin(az), 0.07, cos(az)));
    float3 side = normalize(cross(float3(0.0, 1.0, 0.0), P));
    float3 up = cross(P, side);
    float3 rolled = up * cos(L_END_RING_TILT) + side * sin(L_END_RING_TILT);
    float3 N = normalize(rolled - P * L_END_RING_LIFT);
    float3 eye = -P * L_END_DIST;                 // viewer relative to the planet centre

    // ---- black hole and stars ----
    float3 bhSide = normalize(cross(float3(0.0, 1.0, 0.0), L));
    float3 bhUp = cross(L, bhSide);
    float3 diskN = normalize(bhUp * cos(0.32) + bhSide * sin(0.32) - L * 0.13);
    float trans;
    float3 bent;
    float3 disk = LEndBlackHole(d, L, diskN, time, trans, bent);

    float3 col = float3(0.0007, 0.0008, 0.0014);
    if (withStars) col += LEndStars(bent, pixAng) * 1.3;
    col = col * trans + disk;
    float away = acos(clamp(dot(d, L), -1.0, 1.0));
    col += float3(1.0, 0.74, 0.50) * (0.0022 / (away * away + 0.02)) * 0.45 * saturate(trans + 0.15);

    // ---- planet ----
    float b = dot(eye, d);
    float disc = b * b - (L_END_DIST * L_END_DIST - 1.0);
    bool onPlanet = disc > 0.0 && b < 0.0;
    float tPlanet = onPlanet ? -b - sqrt(disc) : 1e9;
    float ln = dot(L, N);
    if (onPlanet) {
        float3 n = eye + d * tPlanet;
        float lat = dot(n, N);
        float3 e1 = normalize(cross(N, P));
        float3 e2 = cross(N, e1);
        float spin = time * 0.004;
        float2 lon = float2(dot(n, e1), dot(n, e2));
        lon = float2(lon.x * cos(spin) - lon.y * sin(spin), lon.x * sin(spin) + lon.y * cos(spin));
        float swirl = LNoise3(float3(lon.x * 3.0, lat * 9.0, lon.y * 3.0)) * 0.6 + LNoise3(float3(lon.x * 8.0, lat * 26.0, lon.y * 8.0)) * 0.4;
        float wl = lat + (swirl - 0.5) * 0.07;
        float bands = LNoise1(wl * 7.0 + 3.0) * 0.55 + LNoise1(wl * 19.0) * 0.30 + LNoise1(wl * 57.0) * 0.15;
        float3 albedo = lerp(float3(0.52, 0.34, 0.19), float3(0.98, 0.86, 0.60), smoothstep(0.22, 0.78, bands));
        albedo = lerp(albedo, float3(1.0, 0.92, 0.72), exp(-wl * wl * 30.0) * 0.55);
        albedo = lerp(albedo, float3(0.30, 0.34, 0.44), smoothstep(0.62, 0.96, abs(wl)));

        float ndl = dot(n, L);
        float ndv = saturate(dot(n, -d));
        float day = saturate(ndl);
        float lit = lerp(day, 2.0 * day / (day + ndv + 0.05), 0.35) * smoothstep(-0.02, 0.22, ndl);
        float shade = 1.0;
        if (abs(ln) > 1e-3) {
            float s = -dot(n, N) / ln;
            if (s > 0.0) shade = 1.0 - LEndRing(length(n + L * s), 0.006).a * 0.90;
        }
        float3 body = albedo * float3(1.08, 0.98, 0.80) * lit * shade * 1.05;
        body += albedo * float3(0.0105, 0.0080, 0.0055) * (1.0 - abs(lat) * 0.7);   // ring shine keeps the night side readable
        float rim = pow(1.0 - ndv, 3.5);
        body += float3(0.34, 0.52, 1.0) * rim * (0.012 + 0.48 * smoothstep(-0.15, 0.6, ndl));
        col = body;
    } else if (b < 0.0) {
        // thin atmosphere standing off the limb, blazing where the light grazes it
        float3 closest = eye - d * b;
        float m = length(closest);
        float lit = smoothstep(-0.35, 0.65, dot(closest / m, L));
        float3 air = float3(0.30, 0.50, 1.0) * exp(-(m - 1.0) * 75.0) * (0.02 + 0.85 * lit);
        air += float3(0.75, 0.82, 1.0) * exp(-(m - 1.0) * 260.0) * lit * 0.9;
        col += air;
    }

    // ---- rings: the viewer is just above the plane, so only rays heading down into it can meet it ----
    float mu = dot(d, N);
    if (mu < -1e-4) {
        float t = dot(eye, N) / -mu;
        if (t < tPlanet) {
            float3 q = eye + d * t;
            float r = length(q);
            if (r > 1.22 && r < 2.60) {
                float3 rhat = q / r;
                float3 flatDir = normalize(d - N * mu + 1e-6);
                float3 across = cross(N, flatDir);
                float fp = t * pixAng * (abs(dot(flatDir, rhat)) / max(-mu, 1e-3) + abs(dot(across, rhat)));
                float4 ring = LEndRing(r, fp);

                // planet shadow sweeping across the rings
                float sb = dot(q, L);
                float shadow = sb < 0.0 ? smoothstep(0.985, 1.03, length(q - L * sb)) : 1.0;
                float cosL = dot(d, L);
                float forward = 0.36 / pow(1.36 - 1.2 * cosL, 1.5);      // ice scattering toward the light source
                float3 light = float3(1.0, 0.88, 0.70) * (0.17 + 0.10 * forward) * (0.06 + 0.94 * shadow);
                float alpha = 1.0 - exp(-ring.a * 2.6);
                col = col * (1.0 - alpha) + ring.rgb * light * alpha;
            }
        }
    }
    return col;
}

/// Colour distant End terrain fades into: near-black, warming toward the black hole.
float3 LEndFog(float3 d) {
    float toward = pow(saturate(dot(d, L_END_LIGHT_DIR) * 0.5 + 0.5), 5.0);
    float band = exp(-abs(d.y) * 7.0);
    return float3(0.0045, 0.0042, 0.0058) + float3(0.045, 0.031, 0.019) * toward + float3(0.010, 0.0085, 0.0075) * band;
}
