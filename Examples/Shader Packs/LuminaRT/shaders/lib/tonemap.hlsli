#pragma once
// LuminaRT tone mapping and colour grading (original implementation).
// Tone mappers return display-referred GAMMA-encoded values in [0,1]; the grade works in that space.

float3 ToneMapACES(float3 x) {
    // Narkowicz-style ACES fit
    x = max(x, 0.0);
    float3 m = saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
    m = pow(m, 1.0 / 2.2);
    float ml = dot(m, float3(0.2126, 0.7152, 0.0722));
    return lerp(float3(ml, ml, ml), m, 0.94);
}

float3 ToneMapIterationFilmic(float3 x) {
    // Filmic curve with a longer toe (deep contrast) and a soft shoulder, followed by a slight hue-preserving desaturation
    // of the brightest values so highlights roll to white instead of clipping to a primary.
    x = max(x, 0.0);
    float3 m = (x * (6.2 * x + 0.5)) / (x * (6.2 * x + 1.7) + 0.06);   // Hable/Duiker style, output already gamma-ish
    float luma = dot(x, float3(0.2126, 0.7152, 0.0722));
    float white = smoothstep(2.0, 12.0, luma);
    m = lerp(m, float3(1, 1, 1), white * 0.6);
    // per-channel curves push saturation up; pull the result back toward its own luminance (natural, filmic colour)
    float ml = dot(m, float3(0.2126, 0.7152, 0.0722));
    m = lerp(float3(ml, ml, ml), m, 0.93);
    return saturate(m);
}

float3 ToneMapAgX(float3 col) {
    const float3x3 agxMat = float3x3(
        0.84247906, 0.07843360, 0.07922375,
        0.04232824, 0.87846864, 0.07916613,
        0.04237565, 0.07843360, 0.87914297
    );
    col = mul(agxMat, max(col, 0.0));
    col = log2(max(col, 1e-5));
    col = saturate((col + 12.47393) / (4.026069 + 12.47393));
    float3 x2 = col * col;
    float3 x4 = x2 * x2;
    return saturate(15.5 * x4 * x2 - 40.14 * x4 * col + 31.96 * x4 - 6.868 * x2 * col + 0.4298 * x2 + 0.1191 * col - 0.00232);
}

float3 ApplyColorGrading(float3 c, float saturation, float contrast, float warmth, float golden, uint dim) {
    float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    // split toning: cool, slightly teal shadows; warm highlights (stronger near sunrise/sunset)
    float3 shadowTint = (dim == 2u) ? float3(0.97, 0.97, 1.02) : float3(0.93, 0.99, 1.08);
    float3 highTint = float3(1.0 + 0.07 * (warmth - 1.0) * 2.0 + golden * 0.06, 1.0 + golden * 0.01, 1.0 - 0.09 * (warmth - 1.0) * 2.0 - golden * 0.08);
    c *= lerp(shadowTint, highTint, smoothstep(0.05, 0.65, luma));
    c *= lerp(float3(1, 1, 1), float3(1.12, 0.98, 0.76), golden * 0.8);   // golden hour: warm everything, not just the highlights
    luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = lerp(float3(luma, luma, luma), c, saturation);
    // S-curve contrast around mid grey (in gamma space)
    c = saturate(c);
    float3 s = c * c * (3.0 - 2.0 * c);
    c = lerp(c, s, saturate((contrast - 1.0) * 2.4 + 0.06));
    return saturate(c);
}
