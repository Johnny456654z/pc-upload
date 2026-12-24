#include <metal_stdlib>
using namespace metal;

// One piece of liquid metal, drawn by marching rays into a soft shape and looking up what it reflects.
struct Scene {
    float4 view;     // width, height, phase, shape (0 PC, 1 sending, 2 iPhones)
    float4 look;     // drop (0 falling ... 1 swallowed), tint, unused, unused
    float4 stops[8]; // the photo's colours, bottom to top
};

struct Corner { float4 position [[position]]; };

vertex Corner chromeCorner(uint id [[vertex_id]]) {
    return { float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0.0, 1.0) };
}

static float blend(float a, float b, float k) {
    float h = saturate(0.5 + 0.5 * (b - a) / k);
    return mix(b, a, h) - k * h * (1.0 - h);
}

static float ball(float3 p, float3 centre, float radius, float2 stretch) {
    float3 q = p - centre;
    q.xy /= stretch;
    return (length(q) - radius) * min(min(stretch.x, stretch.y), 1.0);
}

static float field(float3 p, constant Scene &s) {
    float t = s.view.z, drop = s.look.x, d, ripple;
    if (s.view.w == 1.0) {
        ripple = 0.05;
        float gulp = smoothstep(0.75, 0.9, drop) * (1.0 - smoothstep(0.9, 1.0, drop));
        d = ball(p, float3(0.0, -0.30, 0.0), 0.66, float2(1.2 + 0.05 * gulp, 0.92 - 0.04 * gulp));
        d = blend(d, ball(p, float3(0.10 + 0.04 * sin(t * 0.7), 0.42 + 0.05 * sin(t * 0.9), 0.05), 0.17, float2(1.0, 1.1)), 0.24);
        if (drop < 1.0) {
            float y = mix(1.35, 0.35, drop * drop);
            d = blend(d, ball(p, float3(-0.22 + 0.2 * drop, y, 0.0), 0.11, float2(1.0, 1.12)), 0.2);
        }
    } else if (s.view.w == 2.0) {
        ripple = 0.045;
        float x = 0.60 + 0.05 * sin(t * 0.6);
        d = ball(p, float3(-x, 0.03 * sin(t * 0.8), 0.0), 0.42, float2(1.0));
        d = blend(d, ball(p, float3(x, 0.03 * sin(t * 0.8 + 2.0), 0.0), 0.42, float2(1.0)), 0.32);
        d = blend(d, ball(p, float3(0.0), 0.12 + 0.02 * sin(t * 0.6), float2(3.0, 0.8)), 0.32);
    } else {
        ripple = 0.07;
        d = ball(p, float3(0.0), 0.60, float2(1.25, 0.86));
        d = blend(d, ball(p, float3(0.42 + 0.08 * sin(t * 0.5), 0.18 + 0.07 * cos(t * 0.6), 0.1), 0.35, float2(1.0)), 0.35);
        d = blend(d, ball(p, float3(-0.48 + 0.06 * cos(t * 0.45), -0.12 + 0.08 * sin(t * 0.55), 0.0), 0.37, float2(1.0, 0.9)), 0.35);
    }
    // Far from the surface the ripples can't be seen, so skip the slow part. This never overshoots.
    if (d > 0.3) return d - ripple * 1.12;
    float a = sin(3.1 * p.x + 1.7 * p.y + t) * sin(2.7 * p.y - 1.3 * p.z + t * 0.8) * sin(2.9 * p.z + 2.1 * p.x + t * 0.6);
    float b = sin(4.6 * p.x - 4.1 * p.y + t * 1.1) * sin(5.2 * p.z + 5.7 * p.y + t * 0.9);
    return d + ripple * (a + 0.12 * b);
}

static float3 reflected(float3 r, constant Scene &s) {
    float w = r.y + 0.09 * sin(3.0 * r.x + 0.8) + 0.012 * sin(6.0 * r.x - 2.0 * r.z);
    float above = 0.05 + 0.95 * pow(1.0 - smoothstep(0.05, 0.95, w), 2.2);
    float below = 0.02 + 0.5 * pow(1.0 - smoothstep(-0.95, -0.12, w), 1.6);
    float window = smoothstep(0.55, 0.6, w) * (1.0 - smoothstep(0.74, 0.8, w)) * smoothstep(-0.7, -0.5, r.x) * (1.0 - smoothstep(0.5, 0.75, r.x));
    float edge = smoothstep(0.72, 0.95, abs(r.x)) * smoothstep(-0.6, -0.1, r.y) * 0.35;
    float horizon = max(fwidth(w), 0.03);
    float light = mix(below, above, smoothstep(-horizon, horizon, w)) + window * 0.9 + edge;
    float3 silver = light * float3(0.95, 0.98, 1.04);
    float u = saturate((w + 1.0) * 0.5) * 7.0;
    int i = int(min(u, 6.0));
    float3 photo = mix(s.stops[i].rgb, s.stops[i + 1].rgb, u - float(i));
    return mix(silver, photo * (0.55 + 0.75 * min(light, 1.3)) + window * 0.7, s.look.y);
}

fragment float4 chromeColour(Corner in [[stage_in]], constant Scene &s [[buffer(0)]]) {
    float2 size = s.view.xy;
    // Fits the whole shape whatever the proportions of the view.
    float wide = s.view.w == 1.0 ? 0.95 : (s.view.w == 2.0 ? 1.45 : 1.30);
    float2 uv = (in.position.xy - 0.5 * size) / (0.5 * min(size.x, size.y * wide)) * 1.14;
    uv.y = -uv.y;

    float z = 1.15, nearest = 9.0, at = z;
    for (int i = 0; i < 44 && z > -1.1; i++) {
        float d = field(float3(uv, z), s);
        if (d < nearest) { nearest = d; at = z; }
        if (d < 0.002) break;
        z -= d * 0.8;
    }
    // A ray that just misses still gets part of the edge's colour, so the outline is smooth.
    float pixel = 1.14 / (0.5 * min(size.x, size.y * wide));
    float cover = 1.0 - smoothstep(0.004, 0.004 + pixel * 1.5, nearest);

    float3 p = float3(uv, at);
    float2 e = float2(0.006, -0.006);
    float3 n = normalize(e.xyy * field(p + e.xyy, s) + e.yyx * field(p + e.yyx, s)
                       + e.yxy * field(p + e.yxy, s) + e.xxx * field(p + e.xxx, s));
    float rim = pow(1.0 - saturate(n.z), 3.0);
    // The very edge mirrors what is just inside it. Otherwise it catches a bright ring.
    n.z = max(n.z, 0.2);
    float3 r = 2.0 * n.z * n - float3(0.0, 0.0, 1.0);
    float3 c = reflected(r, s) * (1.0 - 0.35 * rim) + 0.25 * rim;
    return float4(pow(saturate(c), float3(0.9)) * cover, 1.0);
}
