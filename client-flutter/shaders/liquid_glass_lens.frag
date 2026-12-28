#include <flutter/runtime_effect.glsl>

// DeskLink 六层液态玻璃 · Layer 03 物理边缘折射与 RGB 色散着色器
// 参考《999 个小技巧》第 010 期（枯白啃设计）：
// - rim = 44px 边缘折射带宽，(1 - d / rim)^2.6 幂函数平滑衰减至中心
// - 边缘向内偏移 1.1 * rim，中心轻微放大 +5%
// - 色散 ±15%（红光 ×1.15、绿光 ×1.00、蓝光 ×0.85）
uniform vec2 uSize;
uniform float uRadius;
uniform float uRimWidth;
uniform float uRefraction;
uniform float uDispersion;
uniform float uMagnify;
uniform sampler2D uTexture;

out vec4 fragColor;

float roundedBoxSdf(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + vec2(r);
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 uv = fragCoord / safeSize;

  vec2 halfSize = safeSize * 0.5;
  vec2 local = fragCoord - halfSize;
  float minDim = min(safeSize.x, safeSize.y);
  float radius = min(uRadius, minDim * 0.5);
  float rim = min(uRimWidth, minDim * 0.45);

  // 计算距外边缘的向内距离 d（内部为正）
  float sdf = roundedBoxSdf(local, halfSize, radius);
  float d = max(-sdf, 0.0);

  // 通过数值梯度获取指向内部的单位法向量
  float eps = 1.0;
  float gx = roundedBoxSdf(local + vec2(eps, 0.0), halfSize, radius) -
             roundedBoxSdf(local - vec2(eps, 0.0), halfSize, radius);
  float gy = roundedBoxSdf(local + vec2(0.0, eps), halfSize, radius) -
             roundedBoxSdf(local - vec2(0.0, eps), halfSize, radius);
  vec2 outward = vec2(gx, gy);
  float gLen = length(outward);
  vec2 inwardNormal = gLen > 0.0001 ? (-outward / gLen) : vec2(0.0);

  // 边缘透镜折射量：offset = 1.1 * rim * (1 - d / rim)^2.6 + 5% toward center
  float edgeT = clamp(1.0 - d / max(rim, 1.0), 0.0, 1.0);
  float rimOffsetPx = uRefraction * rim * pow(edgeT, 2.6);
  vec2 centerPullPx = -local * uMagnify * (1.0 - edgeT * 0.5);
  vec2 baseShiftUv = (inwardNormal * rimOffsetPx + centerPullPx) / safeSize;

  // RGB ±15% 色散采样
  vec2 uvR = clamp(uv + baseShiftUv * (1.0 + uDispersion), vec2(0.001), vec2(0.999));
  vec2 uvG = clamp(uv + baseShiftUv, vec2(0.001), vec2(0.999));
  vec2 uvB = clamp(uv + baseShiftUv * (1.0 - uDispersion), vec2(0.001), vec2(0.999));

  float r = texture(uTexture, uvR).r;
  vec4 gSample = texture(uTexture, uvG);
  float b = texture(uTexture, uvB).b;

  fragColor = vec4(r, gSample.g, b, gSample.a);
}
