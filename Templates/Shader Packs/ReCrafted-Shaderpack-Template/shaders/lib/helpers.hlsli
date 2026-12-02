#pragma once
float3 ApplyTemplateGrade(float3 col, float exposure) {
    return saturate(col * exposure);
}

// Material class of a block-texture layer (the `uvw.z` of terrain vertices), from this pack's materials.json.
// Returns 0 when the pack ships no table. Needs FrameConstants (include shaderpack.hlsli or frame.hlsli first).
uint TemplateMaterial(ConstantBuffer<FrameConstants> frame, uint layer) {
    uint idx = asuint(frame.frameMeta.w);
    if (idx == 0u) return 0u;
    ByteAddressBuffer table = ResourceDescriptorHeap[idx];
    return table.Load(layer * 4u);
}
