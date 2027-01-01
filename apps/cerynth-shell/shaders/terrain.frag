#version 440
// Live topographic terrain. Each running agent raises a hill; an agent that
// is waiting for approval tints its contours gold. Shared by the shell and
// the login screen. native.cpp renders the same field on the CPU.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float time;
    float aspect;
    float density;
    float glow;
    vec4 a0;
    vec4 a1;
    vec4 a2;
    vec4 a3;
    vec4 a4;
    vec4 a5;
    vec4 a6;
    vec4 a7;
};

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }

float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x),
               u.y);
}

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 4; ++i) {
        v += a * noise(p);
        p = p * 2.03 + vec2(17.0, 9.0);
        a *= 0.5;
    }
    return v;
}

void hill(vec4 a, vec2 p, inout float h, inout float gold) {
    if (a.z <= 0.0)
        return;
    vec2 d = (p - a.xy) * vec2(aspect, 1.0);
    float r = dot(d, d);
    h += a.z * 0.5 * exp(-r / (0.010 + 0.018 * a.z));
    gold += a.w * exp(-r / 0.03);
}

void main() {
    vec2 p = qt_TexCoord0;
    vec2 q = p * vec2(aspect, 1.0);
    float h = fbm(q * 1.55 + vec2(time * 0.011, time * 0.007)) * 0.95;
    float gold = 0.0;
    hill(a0, p, h, gold);
    hill(a1, p, h, gold);
    hill(a2, p, h, gold);
    hill(a3, p, h, gold);
    hill(a4, p, h, gold);
    hill(a5, p, h, gold);
    hill(a6, p, h, gold);
    hill(a7, p, h, gold);

    float v = h * density;
    float f = fract(v);
    float edge = min(f, 1.0 - f);
    float w = fwidth(v);
    float line = 1.0 - smoothstep(0.0, w * 1.3, edge);
    float major = mod(floor(v + 0.5), 5.0) < 0.5 ? 1.0 : 0.0;

    vec3 valley = vec3(0.075, 0.133, 0.157);   // #13222A
    vec3 ridge = vec3(0.137, 0.224, 0.220);    // #233938
    vec3 base = mix(valley, ridge, smoothstep(0.15, 0.95, h));
    // Moonlight from the upper right, heather-tinted.
    float moon = exp(-dot(p - vec2(0.82, 0.12), p - vec2(0.82, 0.12)) * 3.2);
    base += vec3(0.46, 0.40, 0.55) * moon * 0.10;
    float vignette = smoothstep(1.25, 0.35, length((p - 0.5) * vec2(1.1, 1.3)));
    base *= mix(0.72, 1.0, vignette);

    vec3 jade = vec3(0.435, 0.718, 0.631);     // #6FB7A1
    vec3 antler = vec3(0.890, 0.722, 0.384);   // #E3B862
    vec3 ink = mix(jade, antler, clamp(gold * 1.4, 0.0, 1.0));
    float strength = (0.11 + 0.20 * major + 0.35 * clamp(gold, 0.0, 1.0)) * glow;
    vec3 color = base + ink * line * strength;
    fragColor = vec4(color, 1.0) * qt_Opacity;
}
