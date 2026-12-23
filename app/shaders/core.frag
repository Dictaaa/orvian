#version 460 core
#include <flutter/runtime_effect.glsl>

// Núcleo de Orvian: esfera de plasma con volumen aparente, corona y destello central.
uniform vec2 uSize;
uniform float uTime;    // tiempo acumulado (ya acelerado según la actividad)
uniform float uEnergy;  // 0 reposo .. 1 máxima actividad
uniform float uLevel;   // amplitud de voz 0..1
uniform float uWarm;    // 0 azul/violeta .. 1 hablando (más cálido)
uniform float uBirth;   // 0..1 aparición

out vec4 fragColor;

float hash(vec3 p) {
  p = fract(p * vec3(0.1031, 0.1030, 0.0973));
  p += dot(p, p.yxz + 33.33);
  return fract((p.x + p.y) * p.z);
}

float noise(vec3 p) {
  vec3 i = floor(p);
  vec3 f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(
    mix(mix(hash(i), hash(i + vec3(1, 0, 0)), f.x),
        mix(hash(i + vec3(0, 1, 0)), hash(i + vec3(1, 1, 0)), f.x), f.y),
    mix(mix(hash(i + vec3(0, 0, 1)), hash(i + vec3(1, 0, 1)), f.x),
        mix(hash(i + vec3(0, 1, 1)), hash(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm(vec3 p) {
  float v = 0.0;
  float a = 0.5;
  for (int i = 0; i < 4; i++) {
    v += a * noise(p);
    p = p * 2.03 + vec3(1.7, 9.2, 4.1);
    a *= 0.5;
  }
  return v;
}

void main() {
  vec2 uv = (FlutterFragCoord().xy - 0.5 * uSize) / min(uSize.x, uSize.y);
  float d = length(uv);
  float ang = atan(uv.y, uv.x);
  float t = uTime;

  float breathe = 0.008 * sin(t * 0.9);
  float R = (0.150 + breathe + 0.035 * uLevel) * mix(0.02, 1.0, uBirth);
  // Borde vivo: ondula con la voz
  float wob = noise(vec3(cos(ang) * 1.6, sin(ang) * 1.6, t * 0.7)) - 0.5;
  R += wob * (0.012 + 0.05 * uLevel + 0.018 * uEnergy) * uBirth;

  vec3 blue = vec3(0.20, 0.45, 1.00);
  vec3 violet = vec3(0.52, 0.24, 1.00);
  vec3 cyan = vec3(0.35, 0.90, 1.00);
  vec3 rose = vec3(1.00, 0.48, 0.82);
  vec3 accent = mix(cyan, rose, uWarm * 0.75);

  vec3 col = vec3(0.0);
  float inside = 1.0 - smoothstep(R * 0.84, R, d);  // borde difuso: energía, no un planeta

  if (d < R) {
    float z = sqrt(max(R * R - d * d, 0.0)) / R;
    vec3 n = vec3(uv / R, z);
    float s = sin(t * 0.22), c = cos(t * 0.22);
    vec3 q = vec3(c * n.x + s * n.z, n.y, -s * n.x + c * n.z);
    // Doble deformación del dominio: filamentos que fluyen
    vec3 w = vec3(fbm(q * 2.1 + vec3(0.0, t * 0.16, 0.0)),
                  fbm(q * 2.1 + vec3(5.2, 1.3, t * 0.14)),
                  fbm(q * 2.1 + vec3(t * 0.12, 7.7, 2.8)));
    float f = fbm(q * 2.4 + w * (2.1 + 1.1 * uEnergy) + vec3(0.0, 0.0, t * 0.1));
    float fil = pow(1.0 - abs(2.0 * f - 1.0), 5.0);
    float rim = pow(1.0 - z, 2.2);
    vec3 plasma = mix(blue, violet, smoothstep(0.30, 0.68, w.x + 0.25 * n.y));
    col += plasma * (0.10 + 0.75 * f * f);
    col += accent * fil * (0.45 + 0.75 * uEnergy + 0.8 * uLevel);
    col += mix(blue, accent, 0.45) * rim * 0.40;
    // Corazón
    col += (vec3(0.75, 0.86, 1.0) + rose * 0.25 * uWarm)
           * exp(-d * d / (R * R * (0.045 + 0.09 * uLevel + 0.03 * uEnergy))) * (0.85 + 0.7 * uLevel);
    col *= inside;
  }

  // Corona con rayos suaves
  float out_ = max(d - R * 0.9, 0.0);
  float rays = 0.65 + 0.7 * noise(vec3(cos(ang) * 3.0, sin(ang) * 3.0, t * 0.35));
  float halo = exp(-out_ * (13.0 - 4.0 * uEnergy - 4.0 * uLevel)) * (1.0 - inside);
  col += mix(blue, violet, 0.5 + 0.5 * sin(ang + t * 0.3)) * halo * rays * (0.62 + 0.3 * uEnergy + 0.45 * uLevel);
  col += violet * 0.12 * exp(-d * 4.6) * (1.0 + uEnergy);

  // Destello del nacimiento
  float flash = uBirth * (1.0 - uBirth) * 4.0;
  col += vec3(0.65, 0.78, 1.0) * flash * (0.010 / (abs(uv.y) * 7.0 + 0.012)) * exp(-abs(uv.x) * 5.0) * 0.55;
  col *= smoothstep(0.0, 0.12, uBirth);

  col = 1.0 - exp(-col * 1.35);
  col *= 1.0 - smoothstep(0.28, 0.50, d);  // se funde antes del borde del lienzo
  float a = clamp(max(col.r, max(col.g, col.b)), 0.0, 1.0);
  fragColor = vec4(col, a);
}
