#version 440
// Size label: recolours the text with base/accent bands sliding sideways.
// Uses the text's own alpha, so glyph edges stay as the font drew them.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 base;
    vec4 accent;
    float phase; // 0..1, one full band cycle
};

layout(binding = 1) uniform sampler2D source;

void main() {
    vec4 tex = texture(source, qt_TexCoord0);
    // Two bands across the text; cos gives a smooth white -> accent -> white
    float t = 0.5 - 0.5 * cos(6.28318530718 * (qt_TexCoord0.x * 2.0 - phase));
    vec3 col = mix(base.rgb, accent.rgb, t);
    // Only the text's alpha is used: coverage (and the dim ×)
    fragColor = vec4(col * tex.a, tex.a) * qt_Opacity;
}
