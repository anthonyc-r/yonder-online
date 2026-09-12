#version 450
layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec2 texCoord;
layout(location = 3) in vec4 tint;
layout(location = 4) flat in uint flags;
layout(location = 5) flat in vec3 materialFactors;
layout(location = 6) flat in uint terrainMaterial;
layout(set = 0, binding = 0, std140) uniform Frame {
    mat4 vp;
    vec4 skyFog;
    vec4 sunTime;
    vec4 sunColorRain;
    vec4 ambient;
    vec4 cameraOffset;
    vec4 lightPosition[8];
    vec4 lightColor[8];
    mat4 shadowVp[3];
    vec4 shadowRanges;
    uvec4 highlightedObject;
}
frame;
layout(set = 1, binding = 0) uniform sampler2D albedo;
layout(set = 1, binding = 1) uniform sampler2D normalMap;
layout(set = 1, binding = 2) uniform sampler2D ormMap;
layout(set = 1, binding = 3) uniform sampler2DArray terrainAlbedo;
layout(set = 0, binding = 5) uniform sampler2DArrayShadow shadowMap;
layout(location = 0) out vec4 outColor;
float visibility(vec3 n, vec3 sun) {
    if ((flags & 8u) != 0u)
        return 1;
    float distance = length(worldPosition);
    int layer = distance < frame.shadowRanges.x ? 0 : distance < frame.shadowRanges.y ? 1 : 2;
    vec4 clip = frame.shadowVp[layer] * vec4(worldPosition, 1);
    vec3 p = clip.xyz / clip.w;
    p.xy = p.xy * .5 + .5;
    if (any(lessThan(p, vec3(0))) || any(greaterThan(p, vec3(1))))
        return 1;
    float bias = max(.00015, .001 * (1 - max(dot(n, sun), 0)));
    float sum = 0;
    // Separable 3x3 tent, reconstructed by four hardware bilinear comparisons.
    vec2 texel = p.xy / frame.shadowRanges.w - .5, f = fract(texel), base = floor(texel) + .5;
    vec2 w0 = 3 - 2 * f, w1 = 1 + 2 * f, o0 = (2 - f) / w0 - 1, o1 = f / w1 + 1;
    sum += w0.x * w0.y *
           texture(shadowMap, vec4((base + vec2(o0.x, o0.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    sum += w1.x * w0.y *
           texture(shadowMap, vec4((base + vec2(o1.x, o0.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    sum += w0.x * w1.y *
           texture(shadowMap, vec4((base + vec2(o0.x, o1.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    sum += w1.x * w1.y *
           texture(shadowMap, vec4((base + vec2(o1.x, o1.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    return mix(sum / 16, 1, smoothstep(frame.shadowRanges.z * .85, frame.shadowRanges.z, distance));
}
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
    vec2 cell = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(cell), hash(cell + vec2(1, 0)), f.x), mix(hash(cell + vec2(0, 1)), hash(cell + vec2(1)), f.x),
               f.y);
}
vec3 skyColor(vec3 direction) {
    float elevation = max(0, direction.y), haze = pow(1 - elevation, 4);
    vec3 color = mix(frame.skyFog.rgb * .65, frame.skyFog.rgb * 1.18, haze);
    float sun = max(dot(direction, normalize(frame.sunTime.xyz)), 0);
    color += frame.sunColorRain.rgb * (pow(sun, 96) * .15 + smoothstep(.9995, .9998, sun));
    vec2 cloudUv = direction.xz / max(.12, elevation) * 1.5 + vec2(frame.sunTime.w * .004, 0);
    float clouds = noise(cloudUv) * .6 + noise(cloudUv * 2.1) * .28 + noise(cloudUv * 4.3) * .12;
    float coverage = smoothstep(.58 - frame.sunColorRain.w * .2, .8, clouds) * smoothstep(.03, .25, elevation);
    color = mix(color, frame.skyFog.rgb * mix(1.25, .55, frame.sunColorRain.w), coverage);
    float night = 1 - smoothstep(.08, .25, max(frame.sunColorRain.r, frame.sunColorRain.g));
    vec2 stars = vec2(atan(direction.z, direction.x), asin(clamp(direction.y, -1, 1))) * 350;
    float star = step(.998, hash(floor(stars))) * pow(max(0, 1 - length(fract(stars) - .5) * 2), 8);
    color += vec3(star * night * (1 - coverage));
    return color;
}
void main() {
    if ((flags & 512u) != 0u) {
        outColor = vec4(skyColor(normalize(worldPosition)), 1);
        return;
    }
    if ((flags & 64u) != 0u) {
        outColor = vec4(mix(frame.skyFog.rgb, vec3(.65, .75, .85), .5), .18 * frame.sunColorRain.w);
        return;
    }
    if ((flags & 1024u) != 0u) {
        float width = max(.001, (1 - texCoord.y) * .42);
        float curl = sin(texCoord.y * 10 - frame.sunTime.w * 9) * .08 * texCoord.y;
        float alpha = 1 - smoothstep(width * .3, width, abs(texCoord.x - .5 + curl));
        alpha *= 1 - smoothstep(.7, 1, texCoord.y);
        if (alpha < .02)
            discard;
        outColor = vec4(mix(vec3(1, .7, .12), vec3(.9, .12, .015), texCoord.y), alpha * .85);
        return;
    }
    vec4 base = ((flags & 128u) != 0u ? texture(terrainAlbedo, vec3(texCoord, float(terrainMaterial)))
                                      : texture(albedo, texCoord)) *
                tint;
    if (base.a < .35 && (flags & 18u) == 0u)
        discard;
    vec3 n = normalize(worldNormal);
    if ((flags & 2048u) != 0u) {
        vec3 right = vec3(n.z, 0, -n.x);
        float side = (texCoord.x * 2 - 1) * .85;
        n = normalize(right * side + n * sqrt(max(0, 1 - side * side)));
    }
    if ((flags & 4096u) != 0u) {
        vec3 dp1 = dFdx(worldPosition), dp2 = dFdy(worldPosition);
        vec2 duv1 = dFdx(texCoord), duv2 = dFdy(texCoord);
        vec3 t = dp1 * duv2.y - dp2 * duv1.y, b = -dp1 * duv2.x + dp2 * duv1.x;
        if (dot(t, t) > 1e-10 && dot(b, b) > 1e-10) {
            vec3 map = texture(normalMap, texCoord).xyz * 2 - 1;
            map.xy *= materialFactors.z;
            n = normalize(mat3(normalize(t), normalize(b), n) * map);
        }
    }
    vec3 orm = (flags & 8192u) != 0u ? texture(ormMap, texCoord).rgb : vec3(1, 1, 0);
    float rough = clamp(orm.g * materialFactors.y, .08, 1), metal = orm.b * materialFactors.x;
    vec3 viewDir = normalize(-worldPosition), sun = normalize(frame.sunTime.xyz), halfDir = normalize(viewDir + sun);
    float shadow = (flags & 32u) != 0u ? 0 : visibility(n, sun);
    vec3 lighting = ((flags & 32u) != 0u ? vec3(.003) : frame.ambient.rgb) * orm.r +
                    max(dot(n, sun), 0) * frame.sunColorRain.rgb * shadow;
    vec3 result = base.rgb * lighting;
    result += mix(vec3(.04), base.rgb, metal) * pow(max(dot(n, halfDir), 0), mix(96, 3, rough)) * (1 - rough * .7) *
              frame.sunColorRain.rgb * shadow;
    for (int i = 0; i < 8; i++)
        if (frame.lightPosition[i].w > 0) {
            vec3 delta = frame.lightPosition[i].xyz - worldPosition;
            float d = length(delta), atten = max(0, 1 - d / frame.lightPosition[i].w);
            result += base.rgb * frame.lightColor[i].rgb * atten * atten * max(.1, dot(n, normalize(delta)));
        }
    if ((flags & 1u) != 0u)
        result = base.rgb;
    if ((flags & 2u) != 0u) {
        float wave = sin(worldPosition.x * .7 + frame.sunTime.w) * sin(worldPosition.z * .8 - frame.sunTime.w * .8);
        float fresnel = pow(1 - max(dot(n, viewDir), 0), 3);
        result = mix(base.rgb, frame.skyFog.rgb, fresnel * .7) + wave * .018;
        base.a = .62;
    }
    if ((flags & 4u) != 0u)
        result = mix(result, vec3(1, .8, .2), .5);
    float fog = 1 - exp(-length(worldPosition) * frame.skyFog.w);
    if ((flags & 40u) != 0u)
        fog = 0;
    outColor = vec4(mix(result, frame.skyFog.rgb, fog), base.a);
}
