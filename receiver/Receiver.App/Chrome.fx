// The same liquid metal as ios/App/Chrome.metal. Compile with: python tools/make_shader.py
float4 View : register(c0);      // half width, half height (in shape units), phase, ripple
float4 Look : register(c1);      // tint, unused
float4 Ball[4] : register(c2);   // centre, radius
float4 Form[4] : register(c6);   // stretch x, stretch y, softness of the join, thickness
float4 Stops[8] : register(c10); // the photo's colours, bottom to top

float field(float3 p)
{
    float d = 0;
    for (int i = 0; i < 4; i++)
    {
        float3 q = p - Ball[i].xyz;
        q.xy *= Form[i].xy;
        float b = (length(q) - Ball[i].w) * Form[i].w;
        float h = saturate(0.5 + 0.5 * (b - d) * Form[i].z);
        d = i == 0 ? b : lerp(b, d, h) - h * (1 - h) / Form[i].z;
    }
    float t = View.z;
    float3 a = sin(float3(3.1 * p.x + 1.7 * p.y + t, 2.7 * p.y - 1.3 * p.z + t * 0.8, 2.9 * p.z + 2.1 * p.x + t * 0.6));
    float2 b2 = sin(float2(4.6 * p.x - 4.1 * p.y + t * 1.1, 5.2 * p.z + 5.7 * p.y + t * 0.9));
    return d + View.w * (a.x * a.y * a.z + 0.12 * b2.x * b2.y);
}

float4 main(float2 at : TEXCOORD) : COLOR
{
    float2 uv = (at * 2 - 1) * View.xy * float2(1, -1);
    // No leaving the loop early: some graphics cards then lose what was worked out inside it.
    float z = 1.15, nearest = 9, at_z = z;
    [loop] for (int i = 0; i < 44; i++)
    {
        float d = field(float3(uv, z));
        at_z = d < nearest ? z : at_z;
        nearest = min(nearest, d);
        z -= max(d, 0) * 0.8;
    }

    float3 p = float3(uv, at_z), n = 0;
    [loop] for (int k = 0; k < 4; k++)
    {
        float3 e = k == 0 ? float3(1, -1, -1) : k == 1 ? float3(-1, -1, 1) : k == 2 ? float3(-1, 1, -1) : float3(1, 1, 1);
        n += e * field(p + e * 0.006);
    }
    n = normalize(n);
    // The very edge mirrors what's just inside it. Otherwise it catches a bright ring.
    n.z = max(n.z, 0.2);
    float3 r = 2 * n.z * n - float3(0, 0, 1);
    float turned = 1 - saturate(n.z), rim = turned * turned * turned;

    float w = r.y + 0.09 * sin(3 * r.x + 0.8) + 0.012 * sin(6 * r.x - 2 * r.z);
    float above = 0.05 + 0.95 * pow(saturate(1 - smoothstep(0.05, 0.95, w)), 2.2);
    float below = 0.02 + 0.5 * pow(saturate(1 - smoothstep(-0.95, -0.12, w)), 1.6);
    float pane = smoothstep(0.55, 0.6, w) * (1 - smoothstep(0.74, 0.8, w)) * smoothstep(-0.7, -0.5, r.x) * (1 - smoothstep(0.5, 0.75, r.x));
    float horizon = max(fwidth(w), 0.03);
    float light = lerp(below, above, smoothstep(-horizon, horizon, w)) + pane * 0.9 + smoothstep(0.72, 0.95, abs(r.x)) * smoothstep(-0.6, -0.1, r.y) * 0.35;

    float u = saturate((w + 1) * 0.5) * 7;
    float3 photo = Stops[0].rgb;
    photo = lerp(photo, Stops[1].rgb, saturate(u));
    photo = lerp(photo, Stops[2].rgb, saturate(u - 1));
    photo = lerp(photo, Stops[3].rgb, saturate(u - 2));
    photo = lerp(photo, Stops[4].rgb, saturate(u - 3));
    photo = lerp(photo, Stops[5].rgb, saturate(u - 4));
    photo = lerp(photo, Stops[6].rgb, saturate(u - 5));
    photo = lerp(photo, Stops[7].rgb, saturate(u - 6));
    float3 c = lerp(light * float3(0.95, 0.98, 1.04), photo * (0.55 + 0.75 * min(light, 1.3)) + pane * 0.7, Look.x);
    c = pow(saturate(c * (1 - 0.35 * rim) + 0.25 * rim), 0.9);
    // A ray that just misses still gets part of the edge's colour, so the outline is smooth.
    float pixel = max(abs(ddx(uv.x)), 0.0005);
    float cover = 1 - smoothstep(0.004, 0.004 + pixel * 1.5, nearest);
    return float4(c * cover, cover);
}
