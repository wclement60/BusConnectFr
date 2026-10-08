// Native procedural chrome sculpture. No textures or external assets.
// Designed for a 1000 x 900 overlay; u_time is the full composition time.
mat2 scRot(float a) {
    float c = cos(a), s = sin(a);
    return mat2(c, -s, s, c);
}

vec3 scObject(vec3 p, float t) {
    // Keep the aperture readable while the oval section catches moving light.
    p.xz = scRot(0.50 + 0.30 * sin((t - 1.40625) * 1.0)) * p.xz;
    p.yz = scRot(0.30 + 0.10 * cos(t * 1.35)) * p.yz;
    p.xy = scRot(-0.48 + t * 0.34) * p.xy;
    return p;
}

float scDistance(vec3 p, float t) {
    vec3 q = scObject(p, t);
    float angle = atan(q.y, q.x);
    // A smooth, corrugated centerline with a three-half-turn oval section.
    // This makes one continuous, solid silver ribbon rather than a flat ring.
    float radius = 0.91 + 0.075 * cos(3.0 * angle);
    float depth = 0.14 * sin(3.0 * angle);
    vec2 section = vec2(length(q.xy) - radius, q.z - depth);
    section = scRot(1.5 * angle + 0.35) * section;
    return (length(section * vec2(0.86, 1.58)) - 0.265) * 0.52;
}

vec3 scNormal(vec3 p, float t) {
    const float e = 0.0024;
    vec2 k = vec2(1.0, -1.0);
    return normalize(
        k.xyy * scDistance(p + k.xyy * e, t) +
        k.yyx * scDistance(p + k.yyx * e, t) +
        k.yxy * scDistance(p + k.yxy * e, t) +
        k.xxx * scDistance(p + k.xxx * e, t)
    );
}

vec3 scEnvironment(vec3 r) {
    // Analytic studio cards make broad, clean metallic reflections.
    vec3 env = mix(vec3(0.048, 0.057, 0.074), vec3(0.25, 0.275, 0.32),
                   smoothstep(-0.8, 0.85, r.y));
    float key = pow(max(dot(r, normalize(vec3(-0.8, 0.55, 0.65))), 0.0), 6.0);
    float softbox = smoothstep(0.87, 0.93, dot(r, normalize(vec3(-0.32, 0.76, 0.54))));
    float strip = exp(-pow((r.x - 0.42) * 14.0, 2.0))
                * smoothstep(-0.65, -0.30, r.y)
                * (1.0 - smoothstep(0.55, 0.82, r.y));
    float rim = pow(max(dot(r, normalize(vec3(0.92, -0.18, -0.34))), 0.0), 20.0);
    float blue = pow(max(dot(r, normalize(vec3(-0.5, -0.6, -0.62))), 0.0), 7.0);
    env += vec3(1.0, 0.985, 0.95) * (1.6 * key + 1.65 * softbox + 2.2 * strip);
    env += vec3(0.67, 1.0, 0.022) * rim * 1.7;
    env += vec3(0.08, 0.19, 0.66) * blue * 0.42;
    float broadFill = pow(max(dot(r, normalize(vec3(0.68, 0.32, 0.66))), 0.0), 3.0);
    env += vec3(0.78, 0.82, 0.88) * broadFill * 0.66;
    // A dark reflected horizon supplies the crisp chrome contrast.
    env *= 1.0 - 0.58 * exp(-pow((r.y + 0.10) * 15.0, 2.0));
    return env;
}

vec4 pixel(vec2 uv) {
    float t = max(0.0, u_time - 2.8125);
    vec2 p = uv * 2.0 - 1.0;
    p.x *= u_resolution.x / max(u_resolution.y, 1.0);
    vec3 ro = vec3(0.0, 0.0, 3.7);
    vec3 rd = normalize(vec3(p * 1.32, -3.0));
    // A sphere bound avoids marching the large transparent region.
    float b = dot(ro, rd);
    float c = dot(ro, ro) - 1.48 * 1.48;
    float h = b * b - c;
    if (h < 0.0) return vec4(0.0);
    h = sqrt(h);
    float rayT = max(0.0, -b - h);
    float farT = -b + h;
    float d = 1.0;
    for (int i = 0; i < 60; i++) {
        d = scDistance(ro + rd * rayT, t);
        if (d < 0.0012 || rayT > farT) break;
        rayT += max(d, 0.001);
    }
    if (d > 0.004 || rayT > farT) return vec4(0.0);
    vec3 pos = ro + rd * rayT;
    vec3 normal = scNormal(pos, t);
    vec3 reflected = reflect(rd, normal);
    float facing = max(dot(normal, -rd), 0.0);
    vec3 env = scEnvironment(reflected);
    float fresnel = pow(1.0 - facing, 5.0);
    vec3 color = env * mix(vec3(0.82, 0.85, 0.9), vec3(1.0), fresnel);
    float diffuse = max(dot(normal, normalize(vec3(-0.55, 0.75, 1.0))), 0.0);
    color += vec3(0.24, 0.25, 0.275) * (0.30 + 0.42 * diffuse);
    // Soft geometric occlusion deepens the folds without extra ray casts.
    vec3 q = scObject(pos, t);
    float interior = smoothstep(0.5, 0.98, length(q.xy));
    color *= mix(0.72, 1.0, interior);
    color += vec3(0.62, 0.98, 0.045) * pow(1.0 - facing, 3.0)
             * max(normal.x, 0.0) * 0.22;
    // Filmic highlight compression preserves the broad silver highlights.
    color = color / (vec3(1.0) + color * 0.48);
    color = pow(max(color, vec3(0.0)), vec3(0.92));
    return vec4(color, 1.0);
}
