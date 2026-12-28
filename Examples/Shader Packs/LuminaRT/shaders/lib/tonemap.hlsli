#pragma once
// LuminaRT tone mapping and colour grading (original implementation).
// Tone mappers return display-referred GAMMA-encoded values in [0,1]; the grade works in that space.

float3 ToneMapACES(float3 x) {
    // Narkowicz-style ACES fit with preserved chroma
    x = max(x, 0.0);
    float3 m = saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
    m = pow(m, 1.0 / 2.2);
    return m;
}

float3 ToneMapIterationFilmic(float3 x) {
    // Filmic curve with a deeper toe and smooth highlight shoulder
    x = max(x, 0.0);
    float3 m = (x * (6.2 * x + 0.5)) / (x * (6.2 * x + 1.7) + 0.06);   // Hable/Duiker style, output already gamma-ish
    float luma = dot(x, float3(0.2126, 0.7152, 0.0722));
    float white = smoothstep(3.0, 14.0, luma);
    m = lerp(m, float3(1, 1, 1), white * 0.45);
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
    // split toning: deeper cool-teal shadows; richer warm highlights (stronger near sunrise/sunset)
    float3 shadowTint = (dim == 2u) ? float3(0.95, 0.95, 1.04) : float3(0.88, 0.97, 1.12);
    float3 highTint = float3(1.03 + 0.08 * (warmth - 1.0) * 2.0 + golden * 0.08, 1.0 + golden * 0.01, 0.95 - 0.10 * (warmth - 1.0) * 2.0 - golden * 0.10);
    c *= lerp(shadowTint, highTint, smoothstep(0.05, 0.68, luma));
    c *= lerp(float3(1, 1, 1), float3(1.15, 0.98, 0.74), golden * 0.85);   // golden hour: warm everything, not just the highlights
    luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = lerp(float3(luma, luma, luma), c, saturation * 1.18);
    // Stronger filmic S-curve contrast around mid grey (in gamma space)
    c = saturate(c);
    float3 s = c * c * (3.0 - 2.0 * c);
    c = lerp(c, s, saturate((contrast - 1.0) * 2.6 + 0.24));
    return saturate(c);
}
