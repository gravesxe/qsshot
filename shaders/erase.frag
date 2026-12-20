#version 440
// Editor preview of the pixel eraser: a shape's pixels fade out where the
// eraser strokes drawn after it (maskSource) or the stroke being drawn
// (liveSource) cover them, like qss-edit's destination-out clearing.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
};

layout(binding = 1) uniform sampler2D source;
layout(binding = 2) uniform sampler2D maskSource;
layout(binding = 3) uniform sampler2D liveSource;

void main() {
    float keep = (1.0 - texture(maskSource, qt_TexCoord0).a) * (1.0 - texture(liveSource, qt_TexCoord0).a);
    fragColor = texture(source, qt_TexCoord0) * keep * qt_Opacity;
}
