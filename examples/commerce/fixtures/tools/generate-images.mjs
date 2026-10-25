#!/usr/bin/env node
// Generates the original product artwork for the commerce catalog fixture.
//
// Every image is authored here as an SVG document (shapes, gradients, SVG
// filter lighting and feTurbulence material texture) and rasterized with
// sharp. Nothing is downloaded or traced. Rendering is deterministic: the only
// noise source is feTurbulence with fixed seeds.
//
// Usage: node generate-images.mjs --out <dir>

import { mkdir, readdir, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { parseArgs } from 'node:util';
import sharp from 'sharp';

const SQUARE = { width: 1600, height: 1600 };
const PORTRAIT = { width: 1600, height: 2000 };
const MAX_BYTES = 2 * 1024 * 1024;
const MIN_MARGIN_RATIO = 0.05;
const ALPHA_VISIBLE = 8;

// One key light for the whole set: upper left, fairly high.
const LIGHT = { azimuth: 225, elevation: 52 };

// The Acme brand mark on a 32x28 viewBox.
const LOGO_PATHS = [
  'M21.5758 9.75769L16 0L0 28H11.6255L21.5758 9.75769Z',
  'M26.2381 17.9167L20.7382 28H32L26.2381 17.9167Z',
];

// ---------------------------------------------------------------------------
// Geometry helpers

const num = (value) => {
  if (!Number.isFinite(value)) {
    throw new Error(`Non-finite coordinate in SVG geometry: ${value}`);
  }
  return String(Math.round(value * 100) / 100);
};
const pt = ([x, y]) => `${num(x)} ${num(y)}`;

// Builds a closed path that is mirror-symmetric around x = axis. `start` and
// the final segment end must lie on the axis. Each segment is either [p] (line)
// or [c1, c2, p] (cubic). The left half is derived by mirroring.
function symmetricPath({ axis, start, segments }) {
  const mirror = ([x, y]) => [2 * axis - x, y];
  const ends = [start, ...segments.map((segment) => segment[segment.length - 1])];
  let d = `M${pt(start)}`;
  for (const segment of segments) {
    d += segment.length === 1 ? `L${pt(segment[0])}` : `C${pt(segment[0])} ${pt(segment[1])} ${pt(segment[2])}`;
  }
  for (let index = segments.length - 1; index >= 0; index -= 1) {
    const segment = segments[index];
    const from = mirror(ends[index]);
    d += segment.length === 1 ? `L${pt(from)}` : `C${pt(mirror(segment[1]))} ${pt(mirror(segment[0]))} ${pt(from)}`;
  }
  return `${d}Z`;
}

const mirrorAround = ({ axis }) => `matrix(-1 0 0 1 ${num(2 * axis)} 0)`;

function polygon({ points }) {
  return `M${points.map(pt).join('L')}Z`;
}

// Andrew's monotone chain convex hull.
function convexHull({ points }) {
  const sorted = [...points].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const cross = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const lower = [];
  for (const p of sorted) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) lower.pop();
    lower.push(p);
  }
  const upper = [];
  for (const p of [...sorted].reverse()) {
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) upper.pop();
    upper.push(p);
  }
  return [...lower.slice(0, -1), ...upper.slice(0, -1)];
}

// ---------------------------------------------------------------------------
// Shared SVG building blocks

function svgDocument({ canvas, defs, body }) {
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${canvas.width}" height="${canvas.height}" viewBox="0 0 ${canvas.width} ${canvas.height}"><defs>${defs.join('')}</defs>${body.join('')}</svg>`;
}

function acmeLogo({ cx, cy, width, fill, transform }) {
  const scale = width / 32;
  const placement = `translate(${num(cx)} ${num(cy)})${transform} scale(${num(scale)}) translate(-16 -14)`;
  return `<g transform="${placement}" fill="${fill}">${LOGO_PATHS.map((d) => `<path d="${d}"/>`).join('')}</g>`;
}

// Material lighting: a heavily blurred alpha silhouette plus fine noise forms a
// height map; diffuse lighting from the shared key light gives each part a soft
// rounded volume and a fabric/material grain. A tinted inner rim keeps the
// silhouette legible on white and on black, and a soft offset shadow grounds it.
function materialFilter({ id, canvas, softness, relief, grainFrequency, grain, speckle, seed, rimColor, rimOpacity, rimWidth, shadowOpacity, shadowBlur, shadowOffset }) {
  const gain = 1 / Math.sin((LIGHT.elevation * Math.PI) / 180);
  return `<filter id="${id}" filterUnits="userSpaceOnUse" x="0" y="0" width="${canvas.width}" height="${canvas.height}" color-interpolation-filters="sRGB">`
    + `<feGaussianBlur in="SourceAlpha" stdDeviation="${softness}" result="pillow"/>`
    + `<feTurbulence type="fractalNoise" baseFrequency="${grainFrequency}" numOctaves="3" seed="${seed}" stitchTiles="noStitch" result="noise"/>`
    + `<feComposite in="noise" in2="pillow" operator="arithmetic" k1="0" k2="${grain}" k3="1" k4="0" result="bump"/>`
    + `<feDiffuseLighting in="bump" surfaceScale="${relief}" diffuseConstant="1" lighting-color="#ffffff" result="light"><feDistantLight azimuth="${LIGHT.azimuth}" elevation="${LIGHT.elevation}"/></feDiffuseLighting>`
    + `<feComposite in="SourceGraphic" in2="light" operator="arithmetic" k1="${num(gain)}" k2="0" k3="0" k4="0" result="lit"/>`
    // Zero-mean surface speckle (powder coat, glaze, paper tooth): grey noise
    // added around 0.5, then clipped back to the silhouette.
    + '<feColorMatrix in="noise" type="matrix" values="0.33 0.33 0.33 0 0  0.33 0.33 0.33 0 0  0.33 0.33 0.33 0 0  0 0 0 0 1" result="speckleNoise"/>'
    + `<feComposite in="lit" in2="speckleNoise" operator="arithmetic" k1="0" k2="1" k3="${speckle}" k4="${num(-speckle / 2)}" result="speckled"/>`
    + `<feComposite in="speckled" in2="SourceAlpha" operator="in" result="shaded"/>`
    + `<feMorphology in="SourceAlpha" operator="erode" radius="${rimWidth}" result="inner"/>`
    + `<feComposite in="SourceAlpha" in2="inner" operator="out" result="ring"/>`
    + `<feGaussianBlur in="ring" stdDeviation="${num(rimWidth / 2)}" result="ringSoft"/>`
    + `<feFlood flood-color="${rimColor}" flood-opacity="${rimOpacity}" result="rimPaint"/>`
    + `<feComposite in="rimPaint" in2="ringSoft" operator="in" result="rimRaw"/>`
    + `<feComposite in="rimRaw" in2="SourceAlpha" operator="in" result="rim"/>`
    + `<feGaussianBlur in="SourceAlpha" stdDeviation="${shadowBlur}" result="shadowBlur"/>`
    + `<feOffset in="shadowBlur" dx="${shadowOffset[0]}" dy="${shadowOffset[1]}" result="shadowShift"/>`
    + `<feFlood flood-color="#000000" flood-opacity="${shadowOpacity}" result="shadowPaint"/>`
    + `<feComposite in="shadowPaint" in2="shadowShift" operator="in" result="shadow"/>`
    + '<feMerge><feMergeNode in="shadow"/><feMergeNode in="shaded"/><feMergeNode in="rim"/></feMerge>'
    + '</filter>';
}

// Presets for the material filter. Colour-dependent parts come from a tone.
const MATERIALS = {
  cotton: { speckle: 0, softness: 20, relief: 20, grainFrequency: 0.85, grain: 0.05, rimWidth: 3, shadowBlur: 14, shadowOffset: [8, 16] },
  knit: { speckle: 0, softness: 24, relief: 16, grainFrequency: 0.55, grain: 0.1, rimWidth: 3, shadowBlur: 14, shadowOffset: [8, 16] },
  nylon: { speckle: 0, softness: 26, relief: 18, grainFrequency: 0.9, grain: 0.04, rimWidth: 3, shadowBlur: 16, shadowOffset: [8, 18] },
  canvas: { speckle: 0, softness: 14, relief: 10, grainFrequency: 0.7, grain: 0.09, rimWidth: 3, shadowBlur: 14, shadowOffset: [8, 16] },
  felt: { speckle: 0, softness: 22, relief: 14, grainFrequency: 0.6, grain: 0.09, rimWidth: 3, shadowBlur: 16, shadowOffset: [8, 18] },
  hard: { speckle: 0.07, softness: 4, relief: 4, grainFrequency: 0.95, grain: 0.14, rimWidth: 2, shadowBlur: 12, shadowOffset: [6, 14] },
  paper: { speckle: 0.05, softness: 6, relief: 4, grainFrequency: 0.9, grain: 0.04, rimWidth: 2, shadowBlur: 10, shadowOffset: [10, 16] },
};

function material({ id, canvas, kind, tone, seed }) {
  return materialFilter({
    id,
    canvas,
    ...MATERIALS[kind],
    seed,
    rimColor: tone.rim,
    rimOpacity: tone.rimOpacity,
    shadowOpacity: 0.26,
  });
}

// `region` is in the user space of the element that references the filter.
function blurFilter({ id, region, deviation }) {
  return `<filter id="${id}" filterUnits="userSpaceOnUse" x="${region.x}" y="${region.y}" width="${region.width}" height="${region.height}" color-interpolation-filters="sRGB"><feGaussianBlur stdDeviation="${deviation}"/></filter>`;
}

const fullRegion = (canvas) => ({ x: 0, y: 0, width: canvas.width, height: canvas.height });

// A soft floor shadow under standing objects.
function contactShadow({ filterId, cx, cy, rx, ry, opacity }) {
  return `<ellipse cx="${num(cx)}" cy="${num(cy)}" rx="${num(rx)}" ry="${num(ry)}" fill="#000000" opacity="${opacity}" filter="url(#${filterId})"/>`;
}

// Fold/crease lines: a dark crease with a lit ridge beside it.
function folds({ filterId, lines, tone }) {
  return lines.map(({ d, width }) =>
    `<path d="${d}" fill="none" stroke="#000000" stroke-opacity="${tone.foldDark}" stroke-width="${width}" stroke-linecap="round" filter="url(#${filterId})"/>`
    + `<path d="${d}" fill="none" stroke="#ffffff" stroke-opacity="${tone.foldLight}" stroke-width="${num(width * 0.6)}" stroke-linecap="round" transform="translate(-${num(width * 0.9)} -${num(width * 0.6)})" filter="url(#${filterId})"/>`).join('');
}

function stitch({ d, tone, width }) {
  return `<path d="${d}" fill="none" stroke="${tone.stitch}" stroke-opacity="0.55" stroke-width="${width}" stroke-dasharray="${num(width * 3)} ${num(width * 2.2)}" stroke-linecap="round"/>`;
}

function stripePattern({ id, base, shade, period, stripe, angle }) {
  return `<pattern id="${id}" width="${period}" height="${period}" patternUnits="userSpaceOnUse" patternTransform="rotate(${angle})"><rect width="${period}" height="${period}" fill="${base}"/><rect width="${stripe}" height="${period}" fill="${shade}"/></pattern>`;
}

function weavePattern({ id, base }) {
  return `<pattern id="${id}" width="6" height="6" patternUnits="userSpaceOnUse"><rect width="6" height="6" fill="${base}"/><rect width="6" height="2" fill="#000000" opacity="0.06"/><rect width="2" height="6" fill="#ffffff" opacity="0.07"/></pattern>`;
}

function knitPattern({ id, base, shade }) {
  return `<pattern id="${id}" width="22" height="18" patternUnits="userSpaceOnUse"><rect width="22" height="18" fill="${base}"/><path d="M1 1L11 15L21 1" fill="none" stroke="${shade}" stroke-width="3.2" stroke-linejoin="round" opacity="0.55"/><path d="M3 0L11 11L19 0" fill="none" stroke="#ffffff" stroke-width="1.6" opacity="0.12"/></pattern>`;
}

function noiseTextureFilter({ id, canvas, frequency, seed, contrast }) {
  return `<filter id="${id}" filterUnits="userSpaceOnUse" x="0" y="0" width="${canvas.width}" height="${canvas.height}" color-interpolation-filters="sRGB">`
    + `<feTurbulence type="fractalNoise" baseFrequency="${frequency}" numOctaves="4" seed="${seed}" stitchTiles="noStitch"/>`
    + `<feColorMatrix type="matrix" values="${contrast} 0 0 0 ${num(0.5 - contrast / 2)}  ${contrast} 0 0 0 ${num(0.5 - contrast / 2)}  ${contrast} 0 0 0 ${num(0.5 - contrast / 2)}  0 0 0 0 1"/>`
    + '</filter>';
}

function linearGradient({ id, x1, y1, x2, y2, stops }) {
  return `<linearGradient id="${id}" gradientUnits="userSpaceOnUse" x1="${num(x1)}" y1="${num(y1)}" x2="${num(x2)}" y2="${num(y2)}">${stops.map(([offset, color, opacity]) => `<stop offset="${offset}" stop-color="${color}" stop-opacity="${opacity}"/>`).join('')}</linearGradient>`;
}

function radialGradient({ id, cx, cy, r, fx, fy, stops }) {
  return `<radialGradient id="${id}" gradientUnits="userSpaceOnUse" cx="${num(cx)}" cy="${num(cy)}" r="${num(r)}" fx="${num(fx)}" fy="${num(fy)}">${stops.map(([offset, color, opacity]) => `<stop offset="${offset}" stop-color="${color}" stop-opacity="${opacity}"/>`).join('')}</radialGradient>`;
}

// Horizontal shading of a lit cylinder spanning x1..x2.
function cylinderGradient({ id, x1, x2, finish }) {
  return linearGradient({ id, x1, y1: 0, x2, y2: 0, stops: CYLINDER_FINISHES[finish] });
}

const CYLINDER_FINISHES = {
  dark: [[0, '#101013', 1], [0.1, '#26262b', 1], [0.24, '#55555e', 1], [0.33, '#33333a', 1], [0.7, '#1f1f24', 1], [0.9, '#2b2b31', 1], [1, '#45454e', 1]],
  light: [[0, '#b3b3b5', 1], [0.1, '#d9d9d9', 1], [0.24, '#ffffff', 1], [0.36, '#f1f1ef', 1], [0.72, '#dcdcda', 1], [0.92, '#c3c3c4', 1], [1, '#cfcfd1', 1]],
  steel: [[0, '#6c7077', 1], [0.08, '#a7abb2', 1], [0.2, '#eef0f3', 1], [0.3, '#9da1a8', 1], [0.46, '#c9ccd1', 1], [0.62, '#7d8188', 1], [0.8, '#b8bbc1', 1], [0.93, '#8a8e95', 1], [1, '#a9adb3', 1]],
};

// ---------------------------------------------------------------------------
// Tones: base colours per product colour, plus the rim used for legibility.

const TONES = {
  black: { fabric: '#2d2d32', deep: '#1a1a1e', lift: '#3c3c43', ink: '#ececea', stitch: '#8a8a92', rim: '#b4b4bd', rimOpacity: 0.5, foldDark: 0.3, foldLight: 0.07, label: '#e8e6e0', labelInk: '#2d2d32', cord: '#4a4a52' },
  white: { fabric: '#f4f4f1', deep: '#d6d6d2', lift: '#ffffff', ink: '#1f1f23', stitch: '#a3a3a0', rim: '#8e8e93', rimOpacity: 0.55, foldDark: 0.1, foldLight: 0.35, label: '#2d2d32', labelInk: '#f4f4f1', cord: '#e2e2de' },
  blue: { fabric: '#3a68c9', deep: '#264c9b', lift: '#4b7ad8', ink: '#f4f4f2', stitch: '#21417f', rim: '#a9c1f2', rimOpacity: 0.35, foldDark: 0.22, foldLight: 0.12, label: '#f1efe8', labelInk: '#3a68c9', cord: '#3a68c9' },
  heather: { fabric: '#a2a4a8', deep: '#7f8185', lift: '#b3b5b9', ink: '#2d2d32', stitch: '#6e7074', rim: '#55575c', rimOpacity: 0.35, foldDark: 0.18, foldLight: 0.16, label: '#2d2d32', labelInk: '#f4f4f1', cord: '#a2a4a8' },
  olive: { fabric: '#5e6a42', deep: '#46502f', lift: '#6f7c50', ink: '#e9e4d2', stitch: '#3b4327', rim: '#c3cc9e', rimOpacity: 0.3, foldDark: 0.25, foldLight: 0.1, label: '#e9e4d2', labelInk: '#46502f', cord: '#5e6a42' },
  tan: { fabric: '#b88a58', deep: '#94693d', lift: '#cba06e', ink: '#3a2a1a', stitch: '#7d5832', rim: '#5d4126', rimOpacity: 0.3, foldDark: 0.2, foldLight: 0.12, label: '#3a2a1a', labelInk: '#cba06e', cord: '#6b4a2b' },
  canvas: { fabric: '#e8dec8', deep: '#cfc3a8', lift: '#f3ead6', ink: '#1f3b5a', stitch: '#a8987a', rim: '#8a7c62', rimOpacity: 0.45, foldDark: 0.12, foldLight: 0.25, label: '#1f3b5a', labelInk: '#e8dec8', cord: '#d9cdb2' },
  berry: { fabric: '#b23a3f', deep: '#86262b', lift: '#c64d51', ink: '#f1e8d6', stitch: '#7a2025', rim: '#f0b0a8', rimOpacity: 0.3, foldDark: 0.22, foldLight: 0.1, label: '#f1e8d6', labelInk: '#b23a3f', cord: '#b23a3f' },
  steel: { fabric: '#b9bdc3', deep: '#7d8188', lift: '#e6e8eb', ink: '#3e4249', stitch: '#7d8188', rim: '#5d6168', rimOpacity: 0.4, foldDark: 0.1, foldLight: 0.2, label: '#3e4249', labelInk: '#e6e8eb', cord: '#7d8188' },
  sticker: { fabric: '#ffffff', deep: '#e3e3e3', lift: '#ffffff', ink: '#1f1f23', stitch: '#cccccc', rim: '#9a9aa0', rimOpacity: 0.6, foldDark: 0.1, foldLight: 0.2, label: '#1f1f23', labelInk: '#ffffff', cord: '#ffffff' },
};

const RAINBOW = ['#e8414d', '#f28a2e', '#f5cf3a', '#46b467', '#3a8de0', '#7b5bd6'];

// ---------------------------------------------------------------------------
// Apparel

// T-shirt front/back on a 1600 square, centred on x = 800.
function tShirt({ canvas, tone, view, print, extras, texture }) {
  const axis = 800;
  const body = symmetricPath({
    axis,
    start: [800, 250],
    segments: [
      [[870, 250], [925, 262], [952, 288]],
      [[1010, 305], [1060, 322], [1112, 346]],
      [[1104, 450], [1112, 560], [1128, 640]],
      [[1134, 900], [1142, 1150], [1146, 1372]],
      [[1010, 1384], [900, 1390], [800, 1390]],
    ],
  });
  const sleeve = 'M1080 334C1200 372 1300 452 1372 562C1340 610 1300 655 1262 698C1210 668 1162 645 1112 628L1060 420Z';
  const sleeveHem = 'M1347 545C1318 588 1282 630 1246 668';
  const defs = [
    material({ id: 'fabric', canvas, kind: 'cotton', tone, seed: 11 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 9 }),
  ];
  if (texture !== null) defs.push(texture.def);
  const textureLayer = (clip) => texture === null ? '' : `<g clip-path="url(#${clip})"><rect width="${canvas.width}" height="${canvas.height}" filter="url(#${texture.id})" opacity="${texture.opacity}" style="mix-blend-mode:multiply"/></g>`;
  defs.push(`<clipPath id="sleeves-clip"><path d="${sleeve}"/><path d="${sleeve}" transform="${mirrorAround({ axis })}"/></clipPath>`, `<clipPath id="body-clip"><path d="${body}"/></clipPath>`);

  const sleeves = `<g filter="url(#fabric)">`
    + `<path d="${sleeve}" fill="${tone.fabric}"/><path d="${sleeve}" fill="${tone.fabric}" transform="${mirrorAround({ axis })}"/>`
    + textureLayer('sleeves-clip')
    + stitch({ d: sleeveHem, tone, width: 3 })
    + `<g transform="${mirrorAround({ axis })}">${stitch({ d: sleeveHem, tone, width: 3 })}</g>`
    + folds({ filterId: 'fold', tone, lines: [{ d: 'M1150 420C1200 470 1240 520 1270 580', width: 16 }, { d: 'M450 420C400 470 360 520 330 580', width: 16 }] })
    + '</g>';

  const neck = view === 'front'
    ? `<path d="M668 292C700 272 750 266 800 266C850 266 900 272 932 292C905 338 860 362 800 362C740 362 695 338 668 292Z" fill="${tone.deep}"/>`
      + `<path d="M662 290C700 264 750 257 800 257C850 257 900 264 938 290" fill="none" stroke="${tone.fabric}" stroke-width="18"/>`
      + `<rect x="772" y="270" width="56" height="40" rx="3" fill="${tone.label}"/>`
      + acmeLogo({ cx: 800, cy: 290, width: 30, fill: tone.labelInk, transform: '' })
      + `<path d="M652 290C690 348 745 375 800 375C855 375 910 348 948 290" fill="none" stroke="${tone.fabric}" stroke-width="26"/>`
      + `<path d="M652 290C690 348 745 375 800 375C855 375 910 348 948 290" fill="none" stroke="#000000" stroke-opacity="0.12" stroke-width="26" stroke-dasharray="2 7"/>`
      + stitch({ d: 'M660 306C700 360 750 389 800 389C850 389 900 360 940 306', tone, width: 3 })
    : `<path d="M650 291C690 264 745 252 800 252C855 252 910 264 950 291" fill="none" stroke="${tone.deep}" stroke-opacity="0.6" stroke-width="20"/>`
      + stitch({ d: 'M655 306C695 280 748 270 800 270C852 270 905 280 945 306', tone, width: 3 });

  const torso = `<g filter="url(#fabric)">`
    + `<path d="${body}" fill="${tone.fabric}"/>`
    + textureLayer('body-clip')
    + neck
    + stitch({ d: 'M462 1345C600 1358 700 1362 800 1362C900 1362 1000 1358 1138 1345', tone, width: 3 })
    + folds({ filterId: 'fold', tone, lines: [
      { d: 'M500 700C560 760 600 820 620 900', width: 22 },
      { d: 'M1100 760C1060 840 1050 930 1060 1020', width: 18 },
      { d: 'M640 1250C700 1290 760 1320 820 1330', width: 18 },
      { d: 'M980 1180C1000 1240 1030 1290 1070 1330', width: 14 },
    ] })
    + print
    + extras
    + '</g>';

  return svgDocument({ canvas, defs, body: [sleeves, torso] });
}

function circlesPrint({ tone }) {
  const rings = [196, 160, 124, 88, 52].map((r) => `<circle cx="800" cy="680" r="${r}" fill="none" stroke="${tone.ink}" stroke-width="16"/>`).join('');
  return `<g opacity="0.94">${rings}<circle cx="800" cy="680" r="18" fill="${tone.ink}"/></g>`
    + acmeLogo({ cx: 800, cy: 940, width: 64, fill: tone.ink, transform: '' });
}

function prismPrint() {
  const top = [800, 540];
  const left = [676, 755];
  const right = [924, 755];
  const entry = [738, 648];
  const exit = [862, 648];
  const fan = RAINBOW.map((color, index) => {
    const y0 = 600 + index * 34;
    return `<path d="M${pt(exit)}L1060 ${y0}L1060 ${y0 + 34}Z" fill="${color}"/>`;
  }).join('');
  return `<g opacity="0.95">`
    + `<path d="M520 712L${pt(entry)}" stroke="#3a3a40" stroke-width="10" stroke-linecap="round"/>`
    + `<path d="M${pt(entry)}L${pt(exit)}" stroke="#c9c9cc" stroke-width="6"/>`
    + fan
    + `<path d="M${pt(top)}L${pt(right)}L${pt(left)}Z" fill="#ffffff" fill-opacity="0.25" stroke="#2a2a2f" stroke-width="12" stroke-linejoin="round"/>`
    + '</g>'
    + acmeLogo({ cx: 800, cy: 880, width: 56, fill: '#2a2a2f', transform: '' });
}

// Glyphs for small sewn-label lettering, drawn as strokes on a 6x10 cell so
// rendering never depends on installed fonts.
const GLYPHS = {
  S: 'M5.6 1.4C5 0.5 4 0 3 0C1.3 0 0.2 1 0.2 2.5C0.2 5.6 5.8 4.3 5.8 7.4C5.8 9 4.6 10 3 10C1.8 10 0.8 9.5 0 8.5',
  A: 'M0 10L3 0L6 10M1.1 6.6H4.9',
  M: 'M0 10V0L3 6.5L6 0V10',
  P: 'M0 10V0H3.6C5 0 6 1 6 2.6C6 4.2 5 5.2 3.6 5.2H0',
  L: 'M0 0V10H6',
  E: 'M6 0H0V10H6M0 5H4.8',
};

function lettering({ text, x, y, height, color }) {
  const scale = height / 10;
  return [...text].map((glyph, index) => {
    if (!(glyph in GLYPHS)) throw new Error(`No glyph for "${glyph}"`);
    return `<path d="${GLYPHS[glyph]}" transform="translate(${num(x + index * 9 * scale)} ${num(y)}) scale(${num(scale)})" fill="none" stroke="${color}" stroke-width="${num(1.5)}" stroke-linecap="round" stroke-linejoin="round"/>`;
  }).join('');
}

function sampleTag() {
  return `<g transform="rotate(-3 640 1215)">`
    + `<rect x="520" y="1172" width="240" height="86" rx="4" fill="#fbfaf6" stroke="#c9c6bd" stroke-width="2"/>`
    + `<rect x="530" y="1182" width="220" height="66" rx="2" fill="none" stroke="#d24b3f" stroke-width="2" stroke-dasharray="6 4"/>`
    + lettering({ text: 'SAMPLE', x: 553, y: 1197, height: 36, color: '#d24b3f' })
    + '</g>';
}

function hoodie({ canvas, tone, view }) {
  const axis = 800;
  const body = symmetricPath({
    axis,
    start: [800, 318],
    segments: [
      [[860, 318], [900, 322], [935, 332]],
      [[1015, 352], [1090, 375], [1152, 404]],
      [[1162, 500], [1166, 600], [1170, 700]],
      [[1174, 900], [1166, 1150], [1158, 1300]],
      [[1150, 1300]],
      [[1146, 1350], [1144, 1380], [1142, 1398]],
      [[1020, 1404], [900, 1406], [800, 1406]],
    ],
  });
  const sleeve = 'M1128 392C1250 448 1322 560 1352 700C1382 860 1396 1030 1404 1192C1360 1200 1300 1200 1248 1194C1238 1040 1214 880 1170 720L1100 520Z';
  const cuff = 'M1250 1186C1300 1192 1360 1192 1404 1184L1408 1300C1362 1312 1308 1312 1262 1302Z';
  const ribId = 'rib';
  const defs = [
    material({ id: 'fabric', canvas, kind: 'cotton', tone, seed: 21 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 10 }),
    stripePattern({ id: ribId, base: tone.fabric, shade: tone.deep, period: 12, stripe: 4, angle: 0 }),
    stripePattern({ id: 'rib-cuff', base: tone.fabric, shade: tone.deep, period: 12, stripe: 4, angle: -3 }),
    `<clipPath id="body-clip"><path d="${body}"/></clipPath>`,
  ];
  const mirrored = (markup) => `${markup}<g transform="${mirrorAround({ axis })}">${markup}</g>`;

  const hoodBack = view === 'front'
    ? `<g filter="url(#fabric)"><path d="M626 404C596 262 690 158 800 158C910 158 1004 262 974 404Z" fill="${tone.fabric}"/></g>`
    : '';
  const sleeves = `<g filter="url(#fabric)">`
    + mirrored(`<path d="${sleeve}" fill="${tone.fabric}"/>`)
    + mirrored(`<path d="${cuff}" fill="url(#rib-cuff)"/>`)
    + mirrored(folds({ filterId: 'fold', tone, lines: [
      { d: 'M1210 640C1250 720 1270 800 1280 900', width: 16 },
      { d: 'M1300 1080C1330 1110 1360 1130 1395 1140', width: 14 },
      { d: 'M1270 1120C1310 1150 1350 1160 1390 1165', width: 10 },
    ] }))
    + '</g>';

  const waistband = `<g clip-path="url(#body-clip)"><rect x="440" y="1300" width="720" height="110" fill="url(#${ribId})"/></g>`
    + `<path d="M452 1300C600 1306 700 1308 800 1308C900 1308 1000 1306 1148 1300" fill="none" stroke="#000000" stroke-opacity="0.18" stroke-width="4"/>`;

  const torsoDetails = view === 'front'
    ? acmeLogo({ cx: 800, cy: 690, width: 128, fill: tone.ink, transform: '' })
      + folds({ filterId: 'fold', tone, lines: [
        { d: 'M520 760C560 820 590 880 600 950', width: 20 },
        { d: 'M1090 780C1060 840 1050 900 1052 960', width: 18 },
      ] })
    : folds({ filterId: 'fold', tone, lines: [
      { d: 'M520 820C560 900 590 980 600 1060', width: 20 },
      { d: 'M1080 840C1050 920 1040 1000 1044 1080', width: 18 },
      { d: 'M700 1150C760 1190 840 1200 900 1180', width: 16 },
    ] });
  const torso = `<g filter="url(#fabric)"><path d="${body}" fill="${tone.fabric}"/>${waistband}${torsoDetails}</g>`;

  if (view === 'back') {
    const hood = symmetricPath({
      axis,
      start: [800, 300],
      segments: [
        [[860, 300], [915, 306], [952, 326]],
        [[968, 470], [940, 640], [800, 712]],
      ],
    });
    const hoodLayer = `<g filter="url(#fabric)"><path d="${hood}" fill="${tone.fabric}"/>`
      + `<path d="M800 304V708" stroke="#000000" stroke-opacity="0.25" stroke-width="5"/>`
      + stitch({ d: 'M814 312V700', tone, width: 3 })
      + stitch({ d: 'M786 312V700', tone, width: 3 })
      + folds({ filterId: 'fold', tone, lines: [{ d: 'M700 420C690 500 700 580 740 640', width: 14 }, { d: 'M905 430C915 510 900 580 865 640', width: 14 }] })
      + '</g>';
    return svgDocument({ canvas, defs, body: [sleeves, torso, hoodLayer] });
  }

  const pocket = symmetricPath({
    axis,
    start: [800, 962],
    segments: [
      [[962, 962]],
      [[1000, 1040], [1048, 1092], [1084, 1130]],
      [[1086, 1290]],
      [[800, 1294]],
    ],
  });
  const pocketLayer = `<g filter="url(#fabric)"><path d="${pocket}" fill="${tone.fabric}"/>`
    + mirrored(`<path d="M962 962C1000 1040 1048 1092 1084 1130" fill="none" stroke="#000000" stroke-opacity="0.3" stroke-width="8"/>`)
    + mirrored(stitch({ d: 'M800 976H950C985 1050 1030 1100 1068 1138V1280', tone, width: 3 }))
    + '</g>';
  const hoodFront = `<g filter="url(#fabric)">`
    + `<path d="M664 380C640 300 712 222 800 222C888 222 960 300 936 380C910 420 856 456 800 470C744 456 690 420 664 380Z" fill="${tone.fabric}"/>`
    + `<path d="M694 368C676 298 734 252 800 252C866 252 924 298 906 368C884 400 846 426 800 438C754 426 716 400 694 368Z" fill="${tone.deep}"/>`
    + `<path d="M694 368C676 298 734 252 800 252C866 252 924 298 906 368" fill="none" stroke="#000000" stroke-opacity="0.25" stroke-width="10" transform="translate(0 6)"/>`
    + '</g>';
  const cords = [
    { d: 'M776 448C770 520 760 600 748 690', end: [748, 690] },
    { d: 'M824 448C832 520 846 590 862 672', end: [862, 672] },
  ].map(({ d, end }) => `<path d="${d}" fill="none" stroke="${tone.cord}" stroke-width="16" stroke-linecap="round"/>`
    + `<path d="${d}" fill="none" stroke="#000000" stroke-opacity="0.18" stroke-width="16" stroke-dasharray="3 6"/>`
    + `<rect x="${end[0] - 9}" y="${end[1] - 4}" width="18" height="44" rx="6" fill="#9a9ca3"/>`).join('');
  const cordLayer = `<g filter="url(#fabric)"><circle cx="776" cy="448" r="12" fill="#9a9ca3"/><circle cx="824" cy="448" r="12" fill="#9a9ca3"/>${cords}</g>`;
  return svgDocument({ canvas, defs, body: [hoodBack, sleeves, torso, pocketLayer, hoodFront, cordLayer] });
}

function babyOnesie({ canvas, tone }) {
  const axis = 800;
  const body = symmetricPath({
    axis,
    start: [800, 352],
    segments: [
      [[860, 352], [900, 340], [924, 322]],
      [[970, 340], [1010, 352], [1050, 368]],
      [[1060, 480], [1070, 560], [1080, 600]],
      [[1092, 760], [1090, 900], [1078, 1010]],
      [[1066, 1100], [1010, 1180], [930, 1250]],
      [[900, 1290]],
      [[880, 1330]],
      [[840, 1336], [820, 1336], [800, 1336]],
    ],
  });
  const sleeve = 'M1030 360C1120 390 1200 450 1250 530C1220 590 1180 630 1134 666C1110 640 1090 620 1074 610L1010 450Z';
  const defs = [
    material({ id: 'fabric', canvas, kind: 'cotton', tone, seed: 31 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 9 }),
  ];
  const mirrored = (markup) => `${markup}<g transform="${mirrorAround({ axis })}">${markup}</g>`;
  const sleeves = `<g filter="url(#fabric)">${mirrored(`<path d="${sleeve}" fill="${tone.fabric}"/>`)}`
    + mirrored(stitch({ d: 'M1230 548C1200 600 1170 630 1140 650', tone, width: 3 }))
    + '</g>';
  const torso = `<g filter="url(#fabric)"><path d="${body}" fill="${tone.fabric}"/>`
    + `<path d="M690 340C730 372 770 382 800 382C830 382 870 372 910 340C880 330 840 326 800 326C760 326 720 330 690 340Z" fill="${tone.deep}"/>`
    + mirrored('<path d="M924 322C900 360 880 380 860 392" fill="none" stroke="#000000" stroke-opacity="0.22" stroke-width="6"/>')
    + mirrored(stitch({ d: 'M930 342C905 378 880 398 850 410', tone, width: 3 }))
    + stitch({ d: 'M700 356C740 390 772 398 800 398C828 398 860 390 900 356', tone, width: 3 })
    + mirrored(stitch({ d: 'M1060 1030C1040 1110 990 1180 916 1246', tone, width: 3 }))
    + `<path d="M720 1284H880" stroke="#000000" stroke-opacity="0.18" stroke-width="4"/>`
    + [744, 800, 856].map((x) => `<circle cx="${x}" cy="1306" r="11" fill="#c9cbd0" stroke="#000000" stroke-opacity="0.25" stroke-width="2"/>`).join('')
    + acmeLogo({ cx: 800, cy: 640, width: 140, fill: tone.ink, transform: '' })
    + folds({ filterId: 'fold', tone, lines: [
      { d: 'M600 760C640 830 650 900 650 980', width: 18 },
      { d: 'M1000 800C980 870 975 940 985 1000', width: 16 },
    ] })
    + '</g>';
  return svgDocument({ canvas, defs, body: [sleeves, torso] });
}

function bomberJacket({ canvas, tone }) {
  const axis = 800;
  const body = symmetricPath({
    axis,
    start: [800, 380],
    segments: [
      [[880, 380], [935, 388], [962, 402]],
      [[1040, 426], [1120, 452], [1192, 482]],
      [[1206, 580], [1208, 700], [1210, 800]],
      [[1226, 1100], [1204, 1400], [1186, 1566]],
      [[1050, 1574], [920, 1576], [800, 1576]],
    ],
  });
  const sleeve = 'M1168 470C1300 530 1372 652 1398 800C1424 1000 1434 1250 1434 1496C1390 1506 1344 1508 1302 1502C1296 1300 1282 1050 1240 880L1150 640Z';
  const cuff = 'M1304 1494C1346 1500 1392 1500 1432 1490L1424 1650C1388 1662 1340 1662 1310 1652Z';
  const waistband = symmetricPath({
    axis,
    start: [800, 1552],
    segments: [[[1152, 1552]], [[1146, 1712]], [[1000, 1720], [900, 1722], [800, 1722]]],
  });
  const defs = [
    material({ id: 'fabric', canvas, kind: 'nylon', tone, seed: 41 }),
    material({ id: 'knit', canvas, kind: 'knit', tone, seed: 42 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 11 }),
    blurFilter({ id: 'sheen', region: fullRegion(canvas), deviation: 26 }),
    stripePattern({ id: 'rib', base: tone.fabric, shade: tone.deep, period: 13, stripe: 5, angle: 0 }),
    stripePattern({ id: 'rib-cuff', base: tone.fabric, shade: tone.deep, period: 13, stripe: 5, angle: -2 }),
  ];
  const mirrored = (markup) => `${markup}<g transform="${mirrorAround({ axis })}">${markup}</g>`;
  const sheen = (d, width) => `<path d="${d}" fill="none" stroke="#ffffff" stroke-opacity="0.16" stroke-width="${width}" stroke-linecap="round" filter="url(#sheen)"/>`;
  const gathers = (x0, x1, y0, y1) => {
    let markup = '';
    for (let x = x0; x <= x1; x += 46) markup += `<path d="M${x} ${y0}L${x + 4} ${y1}" />`;
    return `<g stroke="#000000" stroke-opacity="${tone.foldDark}" stroke-width="10" stroke-linecap="round" filter="url(#fold)">${markup}</g>`;
  };

  const knitParts = `<g filter="url(#knit)">`
    + `<path d="${waistband}" fill="url(#rib)"/>`
    + mirrored(`<path d="${cuff}" fill="url(#rib-cuff)"/>`)
    + mirrored(`<path d="M1304 1494C1346 1500 1392 1500 1432 1490L1431 1516C1390 1524 1344 1524 1303 1518Z" fill="${tone.ink}" opacity="0.55"/>`)
    + `<path d="M448 1580H1152V1604H448Z" fill="${tone.ink}" opacity="0.55"/>`
    + '</g>';
  const sleeves = `<g filter="url(#fabric)">`
    + mirrored(`<path d="${sleeve}" fill="${tone.fabric}"/>`)
    + mirrored(sheen('M1260 620C1320 760 1350 950 1356 1200', 40))
    + mirrored(folds({ filterId: 'fold', tone, lines: [
      { d: 'M1250 760C1290 840 1300 920 1300 1000', width: 16 },
      { d: 'M1310 1360C1350 1400 1390 1420 1430 1430', width: 14 },
      { d: 'M1306 1420C1346 1450 1388 1462 1432 1466', width: 12 },
    ] }))
    + `<g transform="rotate(-6 1320 800)"><rect x="1262" y="700" width="116" height="168" rx="10" fill="${tone.lift}"/>`
    + `<path d="M1276 724H1364" stroke="#2a2a2a" stroke-width="7" stroke-linecap="round"/><rect x="1352" y="716" width="12" height="24" rx="3" fill="#c7c4b8"/>`
    + [1288, 1312, 1336].map((x) => `<rect x="${x}" y="760" width="16" height="70" rx="7" fill="${tone.deep}"/>`).join('')
    + stitch({ d: 'M1270 708H1370V860H1270Z', tone, width: 3 }) + '</g>'
    + '</g>';

  const zipper = `<path d="M800 520V1712" stroke="#1f1f1f" stroke-opacity="0.85" stroke-width="30"/>`
    + `<path d="M794 524V1708" stroke="#c4c0b2" stroke-width="10" stroke-dasharray="6 6"/>`
    + `<path d="M806 530V1708" stroke="#a8a596" stroke-width="10" stroke-dasharray="6 6"/>`
    + `<rect x="782" y="516" width="36" height="46" rx="8" fill="#d4d1c5" stroke="#8e8b80" stroke-width="3"/>`
    + `<path d="M792 556H808L812 640C812 652 788 652 788 640Z" fill="#c9c6ba" stroke="#8e8b80" stroke-width="3"/><circle cx="800" cy="624" r="6" fill="#6f6c62"/>`;
  const welt = mirrored(`<path d="M930 1236L962 1228L1066 1408L1034 1416Z" fill="${tone.deep}"/>${stitch({ d: 'M922 1226L974 1214L1080 1404', tone, width: 3 })}`);
  const torso = `<g filter="url(#fabric)"><path d="${body}" fill="${tone.fabric}"/>`
    + sheen('M560 520C520 700 520 1000 560 1300', 50)
    + sheen('M1050 520C1080 700 1090 900 1080 1100', 34)
    + gathers(470, 1130, 1490, 1562)
    + folds({ filterId: 'fold', tone, lines: [
      { d: 'M520 820C570 900 600 980 610 1080', width: 20 },
      { d: 'M1080 860C1050 940 1040 1020 1046 1110', width: 18 },
    ] })
    + welt
    + zipper
    + `<rect x="955" y="672" width="104" height="96" rx="8" fill="${tone.deep}"/>`
    + acmeLogo({ cx: 1007, cy: 720, width: 70, fill: tone.ink, transform: '' })
    + stitch({ d: 'M962 679H1052V761H962Z', tone, width: 2 })
    + '</g>';
  const collar = `<g filter="url(#knit)">`
    + `<path d="M676 408C720 380 760 374 800 374C840 374 880 380 924 408C900 458 852 494 800 500C748 494 700 458 676 408Z" fill="#d86a24"/>`
    + `<path d="M640 410C700 356 750 346 800 346C850 346 900 356 960 410" fill="none" stroke="url(#rib)" stroke-width="50"/>`
    + mirrored(`<path d="M960 404C930 470 868 516 806 528" fill="none" stroke="url(#rib)" stroke-width="56" stroke-linecap="round"/>`)
    + '</g>';
  return svgDocument({ canvas, defs, body: [sleeves, knitParts, torso, collar] });
}

function dogSweater({ canvas, tone, view }) {
  const axis = 800;
  const defs = [
    material({ id: 'fabric', canvas, kind: 'knit', tone, seed: 51 }),
    knitPattern({ id: 'knit', base: tone.fabric, shade: tone.deep }),
    knitPattern({ id: 'knit-ink', base: tone.ink, shade: '#b9ad94' }),
    stripePattern({ id: 'rib', base: tone.fabric, shade: tone.deep, period: 14, stripe: 6, angle: 0 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 10 }),
  ];
  const mirrored = (markup) => `${markup}<g transform="${mirrorAround({ axis })}">${markup}</g>`;
  if (view === 'flat') {
    const body = symmetricPath({
      axis,
      start: [800, 360],
      segments: [
        [[880, 360], [930, 362], [960, 370]],
        [[1050, 400], [1120, 470], [1150, 560]],
        [[1170, 700], [1160, 900], [1130, 1080]],
        [[1100, 1220], [1000, 1330], [800, 1360]],
      ],
    });
    const sleeve = 'M1120 500C1190 520 1250 560 1290 620C1270 670 1240 700 1200 724C1180 700 1160 690 1140 684Z';
    defs.push(`<clipPath id="body-clip"><path d="${body}"/></clipPath>`);
    const sleeves = `<g filter="url(#fabric)">${mirrored(`<path d="${sleeve}" fill="url(#knit)"/>`)}${mirrored('<path d="M1290 620C1270 670 1240 700 1200 724" fill="none" stroke="url(#rib)" stroke-width="34"/>')}</g>`;
    const stripes = `<g clip-path="url(#body-clip)"><rect x="300" y="760" width="1000" height="64" fill="url(#knit-ink)"/><rect x="300" y="860" width="1000" height="26" fill="url(#knit-ink)"/><rect x="300" y="1060" width="1000" height="26" fill="url(#knit-ink)"/></g>`;
    const torso = `<g filter="url(#fabric)"><path d="${body}" fill="url(#knit)"/>${stripes}`
      + `<path d="M500 1220C640 1330 720 1352 800 1352C880 1352 960 1330 1100 1220" fill="none" stroke="url(#rib)" stroke-width="40"/>`
      + acmeLogo({ cx: 800, cy: 970, width: 120, fill: tone.ink, transform: '' })
      + folds({ filterId: 'fold', tone, lines: [{ d: 'M620 640C650 720 660 800 650 880', width: 18 }, { d: 'M990 660C960 740 955 820 965 900', width: 16 }] })
      + '</g>';
    const collar = `<g filter="url(#fabric)"><path d="M664 250H936L956 392C900 410 850 416 800 416C750 416 700 410 644 392Z" fill="url(#rib)"/>`
      + `<path d="M664 250H936L940 284C890 296 850 300 800 300C750 300 710 296 660 284Z" fill="#000000" opacity="0.12"/></g>`;
    return svgDocument({ canvas, defs, body: [sleeves, torso, collar] });
  }
  // Worn on an invisible dog, seen from the front: collar opening on top,
  // two leg sleeves below the chest.
  const body = symmetricPath({
    axis,
    start: [800, 392],
    segments: [
      [[930, 392], [1020, 420], [1076, 476]],
      [[1136, 540], [1162, 650], [1160, 770]],
      [[1158, 920], [1132, 1050], [1080, 1130]],
      [[1010, 1190], [900, 1212], [800, 1212]],
    ],
  });
  defs.push(`<clipPath id="body-clip"><path d="${body}"/></clipPath>`);
  const leg = 'M872 1050H1076L1064 1312C1010 1334 930 1334 884 1312Z';
  const legs = `<g filter="url(#fabric)">${mirrored(`<path d="${leg}" fill="url(#knit)"/><path d="M884 1260C930 1280 1010 1280 1066 1260L1064 1312C1010 1334 930 1334 884 1312Z" fill="url(#rib)"/><ellipse cx="974" cy="1316" rx="88" ry="16" fill="${tone.deep}"/><ellipse cx="974" cy="1318" rx="70" ry="9" fill="#000000" opacity="0.45"/>`)}</g>`;
  const stripes = `<g clip-path="url(#body-clip)"><path d="M300 900C500 960 1100 960 1300 900V968C1100 1028 500 1028 300 968Z" fill="url(#knit-ink)"/><path d="M300 1010C500 1070 1100 1070 1300 1010V1036C1100 1096 500 1096 300 1036Z" fill="url(#knit-ink)"/></g>`;
  const torso = `<g filter="url(#fabric)"><path d="${body}" fill="url(#knit)"/>${stripes}`
    + acmeLogo({ cx: 800, cy: 790, width: 120, fill: tone.ink, transform: '' })
    + folds({ filterId: 'fold', tone, lines: [{ d: 'M530 620C520 720 540 820 580 900', width: 18 }, { d: 'M1070 620C1080 720 1060 820 1020 900', width: 18 }] })
    + '</g>';
  const collar = `<g filter="url(#fabric)">`
    + '<ellipse cx="800" cy="520" rx="246" ry="150" fill="url(#rib)"/>'
    + `<ellipse cx="800" cy="512" rx="178" ry="96" fill="${tone.deep}"/>`
    + '<ellipse cx="800" cy="500" rx="150" ry="70" fill="#000000" opacity="0.4"/>'
    + '<path d="M622 512C640 460 720 416 800 416C880 416 960 460 978 512" fill="none" stroke="#000000" stroke-opacity="0.35" stroke-width="12"/>'
    + '</g>';
  return svgDocument({ canvas, defs, body: [legs, torso, collar] });
}

// ---------------------------------------------------------------------------
// Bags

function drawstringBag({ canvas, tone }) {
  const bag = 'M432 362L1168 362C1182 700 1192 1050 1176 1330C1172 1370 1142 1388 1102 1388L498 1388C458 1388 428 1370 424 1330C408 1050 418 700 432 362Z';
  const defs = [
    material({ id: 'fabric', canvas, kind: 'nylon', tone, seed: 61 }),
    material({ id: 'cord', canvas, kind: 'hard', tone, seed: 62 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 10 }),
  ];
  const cord = (d) => `<path d="${d}" fill="none" stroke="${tone.cord}" stroke-width="22" stroke-linecap="round"/>`
    + `<path d="${d}" fill="none" stroke="#000000" stroke-opacity="0.22" stroke-width="22" stroke-dasharray="4 7"/>`
    + `<path d="${d}" fill="none" stroke="#ffffff" stroke-opacity="0.18" stroke-width="6" transform="translate(-4 -3)"/>`;
  const gatherLines = [];
  for (let x = 470; x <= 1130; x += 55) gatherLines.push({ d: `M${x} 440C${x + 6} 500 ${x - 6} 560 ${x + 4} 640`, width: 12 });
  const bagLayer = `<g filter="url(#fabric)"><path d="${bag}" fill="${tone.fabric}"/>`
    + `<path d="M430 362H1170L1171 446C1000 452 600 452 429 446Z" fill="${tone.lift}" opacity="0.5"/>`
    + stitch({ d: 'M440 436C600 444 1000 444 1160 436', tone, width: 3 })
    + folds({ filterId: 'fold', tone, lines: [...gatherLines, { d: 'M560 900C600 1020 610 1140 600 1280', width: 18 }, { d: 'M1040 920C1010 1040 1000 1160 1010 1290', width: 16 }] })
    + acmeLogo({ cx: 800, cy: 880, width: 270, fill: tone.ink, transform: '' })
    + `<path d="M430 1250L560 1388H498C458 1388 428 1370 424 1330Z" fill="${tone.deep}"/><path d="M1170 1250L1040 1388H1102C1142 1388 1172 1370 1176 1330Z" fill="${tone.deep}"/>`
    + '</g>';
  const cords = `<g filter="url(#cord)">`
    + cord('M452 372C512 120 1088 120 1148 372')
    + cord('M472 378C540 160 1060 160 1128 378')
    + cord('M446 376C392 700 392 1060 470 1340')
    + cord('M1154 376C1208 700 1208 1060 1130 1340')
    + [[470, 1340], [1130, 1340]].map(([x, y]) => `<circle cx="${x}" cy="${y}" r="26" fill="#b9bcc2"/><circle cx="${x}" cy="${y}" r="13" fill="#3a3a40"/>`).join('')
    + '<circle cx="446" cy="376" r="22" fill="#b9bcc2"/><circle cx="1154" cy="376" r="22" fill="#b9bcc2"/>'
    + '</g>';
  return svgDocument({ canvas, defs, body: [bagLayer, cords] });
}

function geoTote({ canvas }) {
  const tone = TONES.canvas;
  const bag = 'M442 566L1158 566L1186 1384C1187 1398 1176 1408 1160 1408L440 1408C424 1408 413 1398 414 1384Z';
  const defs = [
    material({ id: 'fabric', canvas, kind: 'canvas', tone, seed: 71 }),
    weavePattern({ id: 'weave', base: tone.fabric }),
    weavePattern({ id: 'weave-strap', base: tone.deep }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 10 }),
  ];
  const palette = ['#1f3b5a', '#e0663a', '#f2c14e', '#3f8f7f'];
  const cell = 130;
  const x0 = 540;
  const y0 = 730;
  let tiles = '';
  for (let row = 0; row < 4; row += 1) {
    for (let col = 0; col < 4; col += 1) {
      const x = x0 + col * cell;
      const y = y0 + row * cell;
      const upper = palette[(row * 3 + col * 2) % palette.length];
      const lower = palette[(row + col * 3 + 1) % palette.length];
      const flip = (row + col) % 2 === 0;
      const a = flip ? polygon({ points: [[x, y], [x + cell, y], [x, y + cell]] }) : polygon({ points: [[x, y], [x + cell, y], [x + cell, y + cell]] });
      const b = flip ? polygon({ points: [[x + cell, y], [x + cell, y + cell], [x, y + cell]] }) : polygon({ points: [[x, y], [x + cell, y + cell], [x, y + cell]] });
      tiles += `<path d="${a}" fill="${upper}"/>`;
      if ((row * 4 + col) % 3 !== 1) tiles += `<path d="${b}" fill="${lower}"/>`;
    }
  }
  const strap = (d, fill) => `<path d="${d}" fill="none" stroke="${fill}" stroke-width="54" stroke-linecap="butt"/>`;
  const backStrap = `<g filter="url(#fabric)">${strap('M594 600C580 210 1020 210 1006 600', 'url(#weave-strap)')}</g>`;
  const bagLayer = `<g filter="url(#fabric)"><path d="${bag}" fill="url(#weave)"/>`
    + `<path d="M442 566H1158L1161 640H439Z" fill="#000000" opacity="0.05"/>`
    + stitch({ d: 'M446 630H1154', tone, width: 3 })
    + `<g opacity="0.9">${tiles}</g>`
    + `<rect x="${x0}" y="${y0}" width="${cell * 4}" height="${cell * 4}" fill="url(#weave)" opacity="0.25" style="mix-blend-mode:multiply"/>`
    + acmeLogo({ cx: 1080, cy: 1330, width: 70, fill: tone.ink, transform: '' })
    + folds({ filterId: 'fold', tone, lines: [{ d: 'M500 700C520 900 520 1100 500 1300', width: 18 }, { d: 'M1100 720C1090 900 1100 1100 1120 1280', width: 14 }] })
    + '</g>';
  const frontStrap = `<g filter="url(#fabric)">${strap('M640 680C632 300 968 300 960 680', 'url(#weave-strap)')}`
    + [640, 960].map((x) => `<rect x="${x - 34}" y="600" width="68" height="84" fill="url(#weave-strap)"/><path d="M${x - 26} 608H${x + 26}V676H${x - 26}ZL${x + 26} 676M${x + 26} 608L${x - 26} 676" fill="none" stroke="${tone.stitch}" stroke-width="3" stroke-opacity="0.8"/>`).join('')
    + '</g>';
  return svgDocument({ canvas, defs, body: [backStrap, bagLayer, frontStrap] });
}

// ---------------------------------------------------------------------------
// Drinkware

function tumbler({ canvas, tone, finish }) {
  const defs = [
    material({ id: 'hard', canvas, kind: 'hard', tone, seed: 81 }),
    blurFilter({ id: 'floor', region: fullRegion(canvas), deviation: 26 }),
    blurFilter({ id: 'glint', region: fullRegion(canvas), deviation: 8 }),
    cylinderGradient({ id: 'body', x1: 530, x2: 1070, finish }),
    cylinderGradient({ id: 'band', x1: 524, x2: 1076, finish: 'steel' }),
    cylinderGradient({ id: 'lid', x1: 520, x2: 1080, finish: 'dark' }),
    linearGradient({ id: 'lid-top', x1: 0, y1: 250, x2: 0, y2: 330, stops: [[0, '#4a4a52', 1], [1, '#24242a', 1]] }),
  ];
  const body = 'M532 372L1068 372L1012 1352C1010 1376 960 1394 800 1394C640 1394 590 1376 588 1352Z';
  const shape = `<g filter="url(#hard)">`
    + `<path d="${body}" fill="url(#body)"/>`
    + `<path d="M560 1290C640 1316 960 1316 1040 1290" fill="none" stroke="#000000" stroke-opacity="0.12" stroke-width="6"/>`
    + `<path d="M630 420L668 1330" stroke="#ffffff" stroke-opacity="${finish === 'dark' ? 0.28 : 0.6}" stroke-width="26" stroke-linecap="round" filter="url(#glint)"/>`
    + `<path d="M1010 420L978 1300" stroke="#ffffff" stroke-opacity="${finish === 'dark' ? 0.12 : 0.3}" stroke-width="14" stroke-linecap="round" filter="url(#glint)"/>`
    + `<path d="M524 336H1076V384C1000 402 600 402 524 384Z" fill="url(#band)"/>`
    + `<path d="M520 300C520 278 640 262 800 262C960 262 1080 278 1080 300V344C1000 362 600 362 520 344Z" fill="url(#lid)"/>`
    + `<ellipse cx="800" cy="290" rx="276" ry="34" fill="url(#lid-top)"/>`
    + `<ellipse cx="800" cy="286" rx="236" ry="24" fill="none" stroke="#000000" stroke-opacity="0.35" stroke-width="5"/>`
    + `<path d="M880 276C900 270 950 272 968 280C960 292 910 296 884 290Z" fill="#111114"/>`
    + `<rect x="700" y="272" width="120" height="22" rx="11" fill="#5a5a63"/>`
    + acmeLogo({ cx: 800, cy: 760, width: 150, fill: tone.ink, transform: '' })
    + '</g>';
  return svgDocument({ canvas, defs, body: [contactShadow({ filterId: 'floor', cx: 810, cy: 1392, rx: 260, ry: 40, opacity: 0.45 }), shape] });
}

function coffeeMug({ canvas, view }) {
  const tone = TONES.white;
  const cx = view === 'front' ? 800 : 730;
  const left = cx - 300;
  const right = cx + 300;
  const top = 480;
  const bottom = 1220;
  const defs = [
    material({ id: 'hard', canvas, kind: 'hard', tone, seed: 91 }),
    blurFilter({ id: 'floor', region: fullRegion(canvas), deviation: 24 }),
    blurFilter({ id: 'glint', region: fullRegion(canvas), deviation: 9 }),
    cylinderGradient({ id: 'body', x1: left, x2: right, finish: 'light' }),
    linearGradient({ id: 'inside', x1: 0, y1: top - 50, x2: 0, y2: top + 50, stops: [[0, '#9b9b9d', 1], [0.6, '#d4d4d3', 1], [1, '#ececea', 1]] }),
    linearGradient({ id: 'handle', x1: right - 40, y1: 0, x2: right + 230, y2: 0, stops: [[0, '#bcbcbe', 1], [0.35, '#ffffff', 1], [0.7, '#dededc', 1], [1, '#bdbdbf', 1]] }),
  ];
  const handle = view === 'side'
    ? `<path d="M${right - 20} 600C${right + 230} 560 ${right + 260} 1010 ${right - 20} 1060L${right - 20} 980C${right + 160} 950 ${right + 160} 660 ${right - 20} 680Z" fill="url(#handle)"/>`
      + `<path d="M${right + 40} 640C${right + 190} 660 ${right + 190} 950 ${right + 40} 990" fill="none" stroke="#ffffff" stroke-opacity="0.7" stroke-width="10" stroke-linecap="round" filter="url(#glint)"/>`
    : `<path d="M${right - 30} 620C${right + 80} 610 ${right + 96} 1000 ${right - 30} 1040L${right - 30} 980C${right + 34} 960 ${right + 34} 690 ${right - 30} 690Z" fill="url(#handle)"/>`;
  const logo = view === 'front'
    ? acmeLogo({ cx, cy: 850, width: 240, fill: '#1f1f23', transform: '' })
    : acmeLogo({ cx: cx - 120, cy: 850, width: 200, fill: '#1f1f23', transform: ' scale(0.72 1)' });
  const shape = `<g filter="url(#hard)">${handle}`
    + `<path d="M${left} ${top}V${bottom - 40}C${left} ${bottom + 10} ${right} ${bottom + 10} ${right} ${bottom - 40}V${top}Z" fill="url(#body)"/>`
    + `<ellipse cx="${cx}" cy="${top}" rx="300" ry="56" fill="#f6f6f4"/>`
    + `<ellipse cx="${cx}" cy="${top + 4}" rx="278" ry="46" fill="url(#inside)"/>`
    + `<path d="M${left + 70} ${top + 60}V${bottom - 70}" stroke="#ffffff" stroke-opacity="0.85" stroke-width="34" stroke-linecap="round" filter="url(#glint)"/>`
    + `<path d="M${left} ${bottom - 60}C${left} ${bottom - 10} ${right} ${bottom - 10} ${right} ${bottom - 60}" fill="none" stroke="#000000" stroke-opacity="0.08" stroke-width="10"/>`
    + logo
    + '</g>';
  return svgDocument({ canvas, defs, body: [contactShadow({ filterId: 'floor', cx: cx + 20, cy: bottom - 4, rx: 330, ry: 44, opacity: 0.4 }), shape] });
}

function petBowl({ canvas }) {
  const tone = TONES.steel;
  const defs = [
    material({ id: 'hard', canvas, kind: 'hard', tone, seed: 101 }),
    blurFilter({ id: 'floor', region: fullRegion(canvas), deviation: 26 }),
    blurFilter({ id: 'glint', region: fullRegion(canvas), deviation: 7 }),
    cylinderGradient({ id: 'skirt', x1: 230, x2: 1370, finish: 'steel' }),
    linearGradient({ id: 'inner', x1: 340, y1: 0, x2: 1260, y2: 0, stops: [[0, '#d9dce0', 1], [0.25, '#8d9198', 1], [0.5, '#c4c7cc', 1], [0.75, '#f3f4f6', 1], [1, '#9a9ea5', 1]] }),
    linearGradient({ id: 'rim', x1: 0, y1: 520, x2: 0, y2: 900, stops: [[0, '#f5f6f8', 1], [0.5, '#a5a9b0', 1], [1, '#e6e8eb', 1]] }),
    radialGradient({ id: 'floor-of-bowl', cx: 760, cy: 780, r: 280, fx: 700, fy: 760, stops: [[0, '#f2f3f5', 1], [0.6, '#b1b5bb', 1], [1, '#878b92', 1]] }),
  ];
  let rings = '';
  for (let k = 0; k < 9; k += 1) rings += `<ellipse cx="800" cy="${num(784 - k * 6)}" rx="${num(250 + k * 22)}" ry="${num(88 + k * 8)}" fill="none" stroke="#ffffff" stroke-opacity="0.12" stroke-width="2"/>`;
  const shape = `<g filter="url(#hard)">`
    + `<path d="M330 700C300 820 260 940 232 1060C232 1140 500 1196 800 1196C1100 1196 1368 1140 1368 1060C1340 940 1300 820 1270 700Z" fill="url(#skirt)"/>`
    + `<path d="M246 1040C260 1120 520 1170 800 1170C1080 1170 1340 1120 1354 1040" fill="none" stroke="#000000" stroke-opacity="0.18" stroke-width="8"/>`
    + `<ellipse cx="800" cy="700" rx="490" ry="178" fill="url(#rim)"/>`
    + `<ellipse cx="800" cy="704" rx="446" ry="152" fill="url(#inner)"/>`
    + `<ellipse cx="800" cy="782" rx="262" ry="92" fill="url(#floor-of-bowl)"/>`
    + rings
    + `<path d="M420 760C460 840 560 880 640 890" fill="none" stroke="#ffffff" stroke-opacity="0.55" stroke-width="16" stroke-linecap="round" filter="url(#glint)"/>`
    + `<path d="M380 900C360 960 350 1000 345 1060" fill="none" stroke="#ffffff" stroke-opacity="0.6" stroke-width="22" stroke-linecap="round" filter="url(#glint)"/>`
    + acmeLogo({ cx: 800, cy: 1020, width: 150, fill: '#4a4e55', transform: ' scale(1 0.82)' })
    + '</g>';
  return svgDocument({ canvas, defs, body: [contactShadow({ filterId: 'floor', cx: 810, cy: 1176, rx: 600, ry: 60, opacity: 0.4 }), shape] });
}

// ---------------------------------------------------------------------------
// Headwear

// Three-quarter view, bill pointing to the front left.
function babyCap({ canvas, tone }) {
  const crown = 'M468 962C444 690 616 478 860 478C1084 478 1214 650 1224 880C1226 924 1212 952 1188 962C1000 994 650 994 468 962Z';
  const bill = 'M520 946C420 944 286 966 214 1010C176 1036 194 1072 252 1078C430 1096 640 1068 790 994C710 968 610 950 520 946Z';
  const defs = [
    material({ id: 'fabric', canvas, kind: 'canvas', tone, seed: 111 }),
    weavePattern({ id: 'weave', base: tone.fabric }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 9 }),
    linearGradient({ id: 'bill-shade', x1: 0, y1: 940, x2: 0, y2: 1090, stops: [[0, '#000000', 0.25], [0.3, '#000000', 0], [1, '#ffffff', 0.08]] }),
  ];
  let billStitches = '';
  for (let k = 1; k <= 4; k += 1) {
    const inset = k * 18;
    billStitches += stitch({ d: `M${232 + inset * 1.4} ${1050 - inset * 0.55}C${420 + inset} ${1070 - inset * 0.7} ${620} ${1050 - inset * 0.8} ${760 - inset * 0.4} ${992 - inset * 0.15}`, tone, width: 3 });
  }
  const seams = ['M860 484C760 560 640 760 604 976', 'M860 484C910 600 960 800 976 986', 'M860 484C1000 560 1124 700 1180 912'];
  const crownLayer = `<g filter="url(#fabric)"><path d="${crown}" fill="url(#weave)"/>`
    + seams.map((d) => `<path d="${d}" fill="none" stroke="#000000" stroke-opacity="0.24" stroke-width="5"/>${stitch({ d, tone, width: 3 })}`).join('')
    + `<circle cx="1050" cy="660" r="11" fill="${tone.deep}" stroke="${tone.stitch}" stroke-width="3"/><circle cx="700" cy="640" r="11" fill="${tone.deep}" stroke="${tone.stitch}" stroke-width="3"/>`
    + `<path d="M1112 968C1126 914 1176 900 1214 918" fill="none" stroke="#000000" stroke-opacity="0.35" stroke-width="12" stroke-linecap="round"/>`
    + acmeLogo({ cx: 760, cy: 770, width: 150, fill: tone.ink, transform: ' skewY(-6) scale(0.9 1)' })
    + folds({ filterId: 'fold', tone, lines: [{ d: 'M530 760C540 830 556 890 576 940', width: 14 }, { d: 'M1150 740C1160 810 1166 870 1170 930', width: 14 }] })
    + `<ellipse cx="860" cy="488" rx="36" ry="18" fill="${tone.fabric}"/><ellipse cx="856" cy="483" rx="27" ry="12" fill="${tone.lift}"/>`
    + '</g>';
  const billLayer = `<g filter="url(#fabric)"><path d="${bill}" fill="${tone.deep}" transform="translate(4 16)"/><path d="${bill}" fill="url(#weave)"/><path d="${bill}" fill="url(#bill-shade)"/>${billStitches}</g>`;
  return svgDocument({ canvas, defs, body: [`<g transform="translate(-20 -40)">${crownLayer}${billLayer}</g>`] });
}

function cowboyHat({ canvas, view }) {
  const tone = TONES.tan;
  const defs = [
    material({ id: 'felt', canvas, kind: 'felt', tone, seed: 121 }),
    blurFilter({ id: 'fold', region: fullRegion(canvas), deviation: 12 }),
    linearGradient({ id: 'brim-under', x1: 0, y1: 860, x2: 0, y2: 1040, stops: [[0, '#7a5530', 1], [1, '#a77a4a', 1]] }),
    linearGradient({ id: 'crown-shade', x1: 560, y1: 0, x2: 1040, y2: 0, stops: [[0, '#ffffff', 0.12], [0.35, '#ffffff', 0], [0.75, '#000000', 0.08], [1, '#000000', 0.18]] }),
    linearGradient({ id: 'concho', x1: 0, y1: 0, x2: 60, y2: 60, stops: [[0, '#f1f2f4', 1], [0.5, '#a2a6ad', 1], [1, '#e0e2e5', 1]] }),
  ];
  const band = (d) => `<path d="${d}" fill="#3e2a18"/>`;
  if (view === 'front') {
    const brimBack = 'M196 720C260 740 330 800 420 820C540 790 680 776 800 776C920 776 1060 790 1180 820C1270 800 1340 740 1404 720C1400 800 1340 880 1240 930C1120 990 960 1010 800 1010C640 1010 480 990 360 930C260 880 200 800 196 720Z';
    const crown = 'M548 880C540 760 552 600 590 488C620 410 680 384 728 392C760 398 780 430 800 430C820 430 840 398 872 392C920 384 980 410 1010 488C1048 600 1060 760 1052 880C960 904 640 904 548 880Z';
    const brimFront = 'M196 720C200 800 260 880 360 930C480 990 640 1010 800 1010C960 1010 1120 990 1240 930C1340 880 1400 800 1404 720C1420 790 1390 900 1270 970C1140 1050 960 1076 800 1076C640 1076 460 1050 330 970C210 900 180 790 196 720Z';
    const brimLayer = `<g filter="url(#felt)"><path d="${brimBack}" fill="${tone.fabric}"/><path d="${brimFront}" fill="url(#brim-under)"/>`
      + `<path d="M210 760C300 900 560 1000 800 1000C1040 1000 1300 900 1390 760" fill="none" stroke="#000000" stroke-opacity="0.15" stroke-width="10" filter="url(#fold)"/></g>`;
    const crownLayer = `<g filter="url(#felt)"><path d="${crown}" fill="${tone.fabric}"/><path d="${crown}" fill="url(#crown-shade)"/>`
      + folds({ filterId: 'fold', tone, lines: [{ d: 'M800 440C795 520 790 600 792 660', width: 22 }, { d: 'M650 480C630 560 620 640 625 720', width: 16 }, { d: 'M955 480C975 560 985 640 980 720', width: 16 }] })
      + band('M552 800C650 826 950 826 1048 800L1052 884C960 908 640 908 548 884Z')
      + '<path d="M552 806C650 832 950 832 1048 806" fill="none" stroke="#000000" stroke-opacity="0.3" stroke-width="4"/>'
      + '<circle cx="800" cy="852" r="40" fill="url(#concho)" stroke="#6e7279" stroke-width="3"/>'
      + acmeLogo({ cx: 800, cy: 852, width: 44, fill: '#3e4249', transform: '' })
      + '</g>';
    return svgDocument({ canvas, defs, body: [brimLayer, crownLayer] });
  }
  const brim = 'M176 880C240 830 360 790 500 772C640 760 960 760 1100 772C1240 790 1360 830 1424 880C1430 906 1400 920 1360 916C1240 880 1100 860 960 860H640C500 860 360 880 240 920C200 924 170 906 176 880Z';
  const crown = 'M520 845C515 720 535 590 575 500C600 450 650 430 720 436C770 440 790 466 820 466C850 466 884 436 960 438C1020 440 1050 470 1062 520C1084 620 1090 740 1086 845C900 870 700 870 520 845Z';
  const brimLayer = `<g filter="url(#felt)"><path d="${brim}" fill="${tone.fabric}"/>`
    + '<path d="M240 900C360 862 500 846 640 846H960C1100 846 1240 862 1360 900" fill="none" stroke="#000000" stroke-opacity="0.18" stroke-width="8"/>'
    + '<path d="M220 870C340 810 520 786 800 784C1080 786 1260 810 1380 870" fill="none" stroke="#ffffff" stroke-opacity="0.18" stroke-width="10" filter="url(#fold)"/></g>';
  const crownLayer = `<g filter="url(#felt)"><path d="${crown}" fill="${tone.fabric}"/><path d="${crown}" fill="url(#crown-shade)"/>`
    + folds({ filterId: 'fold', tone, lines: [{ d: 'M690 470C740 486 780 492 820 492C860 492 900 480 960 470', width: 20 }, { d: 'M600 560C640 600 650 660 640 720', width: 16 }] })
    + band('M522 770C700 796 900 796 1086 770L1086 842C900 868 700 868 520 842Z')
    + '<path d="M940 780L1010 842L980 846Z" fill="#2c1d10"/>'
    + '<circle cx="1020" cy="806" r="28" fill="url(#concho)" stroke="#6e7279" stroke-width="3"/>'
    + acmeLogo({ cx: 1020, cy: 806, width: 30, fill: '#3e4249', transform: '' })
    + '</g>';
  return svgDocument({ canvas, defs, body: [brimLayer, crownLayer] });
}

// ---------------------------------------------------------------------------
// Footwear

function slipOnShoe({ tone, sole, filterId, transform }) {
  const upper = 'M206 944C196 866 236 796 330 764C450 726 590 680 720 626L770 612C880 664 1120 678 1330 556C1394 598 1430 760 1428 944Z';
  const lining = 'M770 612C890 590 1130 580 1330 556C1120 678 880 664 770 612Z';
  const toeBumper = 'M200 944C190 886 214 850 264 832C324 816 386 820 426 832C434 868 436 908 434 944Z';
  const soleShape = 'M186 990C186 956 208 936 240 936H1388C1418 936 1438 952 1438 982L1434 1086C1434 1110 1416 1120 1388 1120H300C230 1120 190 1090 184 1058Z';
  return `<g transform="${transform}"><g filter="url(#${filterId})">`
    + `<path d="${lining}" fill="${tone.deep}"/>`
    + `<path d="${upper}" fill="url(#weave-${tone.name})"/>`
    + `<path d="M770 612C880 664 1120 678 1330 556" fill="none" stroke="${tone.lift}" stroke-width="30" stroke-linecap="round"/>`
    + `<path d="M772 626C882 680 1122 694 1332 572" fill="none" stroke="#000000" stroke-opacity="0.22" stroke-width="6"/>`
    + stitch({ d: 'M450 940C432 860 404 800 344 768', tone, width: 3 })
    + stitch({ d: 'M1210 940C1220 800 1256 680 1326 588', tone, width: 3 })
    + `<path d="M724 628L784 748L850 652Z" fill="${tone.deep}"/>`
    + `<path d="M740 640L784 732M762 636L800 712M786 640L816 690M810 646L832 676" stroke="#000000" stroke-opacity="0.25" stroke-width="3"/>`
    + acmeLogo({ cx: 1070, cy: 806, width: 104, fill: tone.ink, transform: '' })
    + `<path d="${toeBumper}" fill="${sole.base}"/>`
    + `<path d="${soleShape}" fill="${sole.base}"/>`
    + `<path d="M186 1012H1436" stroke="${sole.stripe}" stroke-width="10"/>`
    + `<path d="M192 1078C226 1106 268 1120 300 1120H1388C1416 1120 1434 1110 1434 1086L1435 1072H190Z" fill="#000000" opacity="0.12"/>`
    + stitch({ d: 'M214 960H1414', tone: { stitch: sole.stitch }, width: 2.5 })
    + '</g></g>';
}

function slipOnShoes({ canvas, tone, pair }) {
  const sole = { base: '#f1f0eb', stripe: tone.name === 'black' ? '#2d2d32' : '#c3c3c0', stitch: '#b3b2ac' };
  const defs = [
    material({ id: 'canvas', canvas, kind: 'canvas', tone: { ...tone, rim: tone.name === 'black' ? '#9a9aa3' : tone.rim }, seed: 131 }),
    weavePattern({ id: `weave-${tone.name}`, base: tone.fabric }),
  ];
  const shoes = pair
    ? [
      slipOnShoe({ tone, sole, filterId: 'canvas', transform: 'translate(250 160) scale(0.8) rotate(-7 800 860)' }),
      slipOnShoe({ tone, sole, filterId: 'canvas', transform: 'translate(70 470) scale(0.8) rotate(5 800 860)' }),
    ]
    : [slipOnShoe({ tone, sole, filterId: 'canvas', transform: 'translate(0 -40)' })];
  return svgDocument({ canvas, defs, body: shoes });
}

// ---------------------------------------------------------------------------
// Keyboard

const KEY_ROWS = [
  [['esc', 1, 'accent'], ...Array(12).fill(['k', 1, 'alpha']), ['bksp', 2, 'mod'], ['del', 1, 'mod']],
  [['tab', 1.5, 'mod'], ...Array(12).fill(['k', 1, 'alpha']), ['bsl', 1.5, 'alpha'], ['pgup', 1, 'mod']],
  [['caps', 1.75, 'mod'], ...Array(11).fill(['k', 1, 'alpha']), ['enter', 2.25, 'accent'], ['pgdn', 1, 'mod']],
  [['shift', 2.25, 'mod'], ...Array(10).fill(['k', 1, 'alpha']), ['shift', 1.75, 'mod'], ['up', 1, 'mod'], ['end', 1, 'mod']],
  [['ctrl', 1.25, 'mod'], ['meta', 1.25, 'mod'], ['alt', 1.25, 'mod'], ['space', 6.25, 'alpha'], ['alt', 1, 'mod'], ['fn', 1, 'mod'], ['ctrl', 1, 'mod'], ['left', 1, 'mod'], ['down', 1, 'mod'], ['right', 1, 'mod']],
];

const KEY_COLORS = {
  alpha: { top: '#ecebe6', side: '#bdbab2' },
  mod: { top: '#9b9ea6', side: '#6f727a' },
  accent: { top: '#e0663a', side: '#a9471f' },
};

function keyboard({ canvas, view }) {
  const unit = 72;
  const pad = 30;
  const width = unit * 16 + pad * 2;
  const depth = unit * 5 + pad * 2;
  const angle = view === 'angle' ? (-16 * Math.PI) / 180 : 0;
  const squash = view === 'angle' ? 0.56 : 1;
  const lift = view === 'angle' ? 0.8 : 0.3;
  const center = view === 'angle' ? [800, 820] : [800, 800];
  const project = ([x, y, z]) => {
    const u = x - width / 2;
    const v = y - depth / 2;
    return [center[0] + u * Math.cos(angle) - v * Math.sin(angle), center[1] + (u * Math.sin(angle) + v * Math.cos(angle)) * squash - z * lift];
  };
  const rect = ({ x, y, w, h, z }) => [[x, y, z], [x + w, y, z], [x + w, y + h, z], [x, y + h, z]].map(project);
  const depthOf = ([x, y]) => (x - width / 2) * Math.sin(angle) + (y - depth / 2) * Math.cos(angle);
  // Affine map of the plane at height z, for placing flat artwork on it.
  const planeMatrix = ({ z }) => {
    const origin = project([0, 0, z]);
    const ex = project([1, 0, z]);
    const ey = project([0, 1, z]);
    return `matrix(${num(ex[0] - origin[0])} ${num(ex[1] - origin[1])} ${num(ey[0] - origin[0])} ${num(ey[1] - origin[1])} ${num(origin[0])} ${num(origin[1])})`;
  };
  const caseTone = { rim: '#a6a8b0', rimOpacity: 0.5 };
  const defs = [
    material({ id: 'hard', canvas, kind: 'hard', tone: caseTone, seed: 141 }),
    blurFilter({ id: 'floor', region: fullRegion(canvas), deviation: 24 }),
  ];
  const caseHeight = 46;
  const caseTop = 22;
  const keyTop = 36;
  const shell = convexHull({ points: [...rect({ x: 0, y: 0, w: width, h: depth, z: -caseHeight }), ...rect({ x: 0, y: 0, w: width, h: depth, z: caseTop })] });
  let markup = `<path d="${polygon({ points: shell })}" fill="#1c1d21" stroke="#1c1d21" stroke-width="14" stroke-linejoin="round"/>`
    + `<path d="${polygon({ points: rect({ x: 0, y: 0, w: width, h: depth, z: caseTop }) })}" fill="#34363c" stroke="#34363c" stroke-width="14" stroke-linejoin="round"/>`
    + `<path d="${polygon({ points: rect({ x: pad - 8, y: pad - 8, w: width - 2 * pad + 16, h: depth - 2 * pad + 16, z: caseTop }) })}" fill="#141519"/>`;
  const keys = [];
  KEY_ROWS.forEach((row, rowIndex) => {
    const total = row.reduce((sum, [, size]) => sum + size, 0);
    if (Math.abs(total - 16) > 1e-9) throw new Error(`Keyboard row ${rowIndex} spans ${total} units, expected 16`);
    let cursor = 0;
    for (const [name, size, kind] of row) {
      const x = pad + cursor * unit + 4;
      const y = pad + rowIndex * unit + 4;
      const w = size * unit - 8;
      const h = unit - 8;
      cursor += size;
      keys.push({ name, kind, x, y, w, h, order: depthOf([x + w / 2, y + h / 2]) });
    }
  });
  keys.sort((a, b) => a.order - b.order);
  for (const key of keys) {
    const colors = KEY_COLORS[key.kind];
    const top = { x: key.x + 7, y: key.y + 5, w: key.w - 14, h: key.h - 15, z: keyTop };
    const hull = convexHull({ points: [...rect({ x: key.x, y: key.y, w: key.w, h: key.h, z: 4 }), ...rect(top)] });
    markup += `<path d="${polygon({ points: hull })}" fill="${colors.side}" stroke="${colors.side}" stroke-width="4" stroke-linejoin="round"/>`;
    markup += `<path d="${polygon({ points: rect(top) })}" fill="${colors.top}" stroke="${colors.top}" stroke-width="6" stroke-linejoin="round"/>`;
    const back = rect(top);
    markup += `<path d="M${pt(back[0])}L${pt(back[1])}" stroke="#ffffff" stroke-opacity="0.45" stroke-width="3" stroke-linecap="round"/>`;
    if (key.name === 'esc') {
      markup += `<g transform="${planeMatrix({ z: keyTop })}">${acmeLogo({ cx: top.x + top.w / 2, cy: top.y + top.h / 2, width: 30, fill: '#ffffff', transform: '' })}</g>`;
    }
  }
  const footprint = rect({ x: 0, y: 0, w: width, h: depth, z: -caseHeight });
  const shadowCenter = footprint.reduce((acc, p) => [acc[0] + p[0] / 4, acc[1] + p[1] / 4], [0, 0]);
  const shadow = `<path d="${polygon({ points: footprint })}" fill="#000000" opacity="0.4" filter="url(#floor)" transform="translate(${num(10)} ${num(view === 'angle' ? 26 : 18)})"/>`;
  if (!Number.isFinite(shadowCenter[0])) throw new Error('Keyboard footprint is invalid');
  return svgDocument({ canvas, defs, body: [shadow, `<g filter="url(#hard)">${markup}</g>`] });
}

// ---------------------------------------------------------------------------
// Small goods

function sticker({ canvas, fill }) {
  const tone = TONES.sticker;
  const rotation = -6;
  const scale = 28;
  const placement = `translate(800 800) rotate(${rotation}) scale(${scale}) translate(-16 -14)`;
  const logo = LOGO_PATHS.map((d) => `<path d="${d}"/>`).join('');
  // Filters and gradients resolve in the user space of the element that
  // references them, so they are applied on untransformed wrappers only.
  // The die line is one piece: the gap between the two marks is bridged.
  const bridge = '<path d="M21.5758 9.75769L26.2381 17.9167L20.7382 28H11.6255Z"/>';
  const dieCut = (paint) => `<g transform="${placement}" fill="${paint}" stroke="${paint}" stroke-width="4.6" stroke-linejoin="round">${logo}${bridge}</g>`;
  const toCanvas = ([x, y]) => {
    const radians = (rotation * Math.PI) / 180;
    const u = (x - 16) * scale;
    const v = (y - 14) * scale;
    return [800 + u * Math.cos(radians) - v * Math.sin(radians), 800 + u * Math.sin(radians) + v * Math.cos(radians)];
  };
  const corner = toCanvas([32, 28]);
  const defs = [
    material({ id: 'paper', canvas, kind: 'paper', tone, seed: 151 }),
    blurFilter({ id: 'lift', region: fullRegion(canvas), deviation: 16 }),
    linearGradient({ id: 'gloss', x1: 300, y1: 300, x2: 1300, y2: 1300, stops: [[0, '#ffffff', 0], [0.4, '#ffffff', 0], [0.48, '#ffffff', 0.3], [0.56, '#ffffff', 0], [1, '#ffffff', 0]] }),
    linearGradient({ id: 'rainbow', x1: 250, y1: 700, x2: 1240, y2: 900, stops: RAINBOW.map((color, index) => [num(index / (RAINBOW.length - 1)), color, 1]) }),
    radialGradient({ id: 'curl', cx: corner[0], cy: corner[1], r: 260, fx: corner[0], fy: corner[1], stops: [[0, '#8f8f94', 0.45], [0.35, '#ffffff', 0.25], [1, '#ffffff', 0]] }),
    // clipPath children must be shapes (a <g> is ignored), so each carries the transform.
    `<clipPath id="print-clip">${LOGO_PATHS.map((d) => `<path d="${d}" transform="${placement}"/>`).join('')}</clipPath>`,
    `<mask id="die-mask" maskUnits="userSpaceOnUse" x="0" y="0" width="${canvas.width}" height="${canvas.height}">${dieCut('#ffffff')}</mask>`,
  ];
  // The lifted lower-right corner casts a wider, softer shadow than the rest.
  const shadow = `<g filter="url(#lift)" opacity="0.22"><g transform="translate(12 18)">${dieCut('#000000')}</g></g>`
    + `<ellipse cx="${num(corner[0] + 10)}" cy="${num(corner[1] + 40)}" rx="150" ry="60" fill="#000000" opacity="0.2" filter="url(#lift)"/>`;
  const print = `<rect width="${canvas.width}" height="${canvas.height}" fill="${fill === 'rainbow' ? 'url(#rainbow)' : '#1f1f23'}" clip-path="url(#print-clip)"/>`;
  const stickerLayer = `<g filter="url(#paper)">${dieCut(tone.fabric)}${print}`
    + `<g mask="url(#die-mask)"><rect width="${canvas.width}" height="${canvas.height}" fill="url(#gloss)"/><rect width="${canvas.width}" height="${canvas.height}" fill="url(#curl)"/></g>`
    + '</g>';
  return svgDocument({ canvas, defs, body: [shadow, stickerLayer] });
}

function webcamCover({ canvas, tone, finish }) {
  const defs = [
    material({ id: 'hard', canvas, kind: 'hard', tone, seed: 161 }),
    blurFilter({ id: 'floor', region: fullRegion(canvas), deviation: 22 }),
    blurFilter({ id: 'glint', region: fullRegion(canvas), deviation: 6 }),
    linearGradient({ id: 'face', x1: 0, y1: 650, x2: 0, y2: 950, stops: finish === 'dark' ? [[0, '#3f3f46', 1], [1, '#232328', 1]] : [[0, '#ffffff', 1], [1, '#dcdcda', 1]] }),
    linearGradient({ id: 'slider', x1: 0, y1: 690, x2: 0, y2: 910, stops: finish === 'dark' ? [[0, '#4a4a52', 1], [1, '#2a2a30', 1]] : [[0, '#f7f7f5', 1], [1, '#cfcfcc', 1]] }),
  ];
  const sideColor = finish === 'dark' ? '#141417' : '#b8b8b6';
  const frame = 'M330 680H1270A120 120 0 0 1 1270 920H330A120 120 0 0 1 330 680Z';
  const hole = 'M470 800m-56 0a56 56 0 1 0 112 0a56 56 0 1 0 -112 0Z';
  const shape = `<g transform="rotate(-10 800 800)"><g filter="url(#hard)">`
    + `<path d="${frame}" fill="${sideColor}" transform="translate(0 40)"/>`
    + `<path d="M210 800V840A120 120 0 0 0 330 960H1270A120 120 0 0 0 1390 840V800Z" fill="${sideColor}"/>`
    + `<path d="${frame} ${hole}" fill="url(#face)" fill-rule="evenodd"/>`
    + `<path d="M414 800a56 56 0 0 1 112 0" fill="none" stroke="#000000" stroke-opacity="0.35" stroke-width="10"/>`
    + `<rect x="640" y="716" width="560" height="168" rx="84" fill="#000000" opacity="${finish === 'dark' ? 0.5 : 0.18}"/>`
    + `<rect x="650" y="706" width="560" height="168" rx="84" fill="url(#slider)"/>`
    + [1100, 1124, 1148].map((x) => `<path d="M${x} 748V832" stroke="#000000" stroke-opacity="0.3" stroke-width="7" stroke-linecap="round"/><path d="M${x - 4} 748V832" stroke="#ffffff" stroke-opacity="0.25" stroke-width="3" stroke-linecap="round"/>`).join('')
    + `<path d="M380 700H1220" stroke="#ffffff" stroke-opacity="${finish === 'dark' ? 0.25 : 0.8}" stroke-width="10" stroke-linecap="round" filter="url(#glint)"/>`
    + acmeLogo({ cx: 860, cy: 790, width: 120, fill: tone.ink, transform: '' })
    + '</g></g>';
  return svgDocument({ canvas, defs, body: [contactShadow({ filterId: 'floor', cx: 820, cy: 900, rx: 560, ry: 70, opacity: 0.3 }), shape] });
}

function earbuds({ canvas, tone, finish }) {
  const dark = finish === 'dark';
  const shell = dark ? { base: '#2b2b30', hi: '#5b5b64', lo: '#151518' } : { base: '#f3f3f1', hi: '#ffffff', lo: '#c9c9c7' };
  const tip = dark ? '#3a3a40' : '#dcdcd8';
  const defs = [
    material({ id: 'hard', canvas, kind: 'hard', tone, seed: 171 }),
    blurFilter({ id: 'floor', region: fullRegion(canvas), deviation: 22 }),
    blurFilter({ id: 'glint', region: fullRegion(canvas), deviation: 7 }),
    blurFilter({ id: 'bud-glint', region: { x: -300, y: -300, width: 600, height: 600 }, deviation: 7 }),
    '<clipPath id="lid-clip"><path d="M300 860C300 640 330 520 600 520C870 520 900 640 900 860Z"/></clipPath>',
    linearGradient({ id: 'case-front', x1: 0, y1: 880, x2: 0, y2: 1240, stops: [[0, shell.hi, 1], [0.35, shell.base, 1], [1, shell.lo, 1]] }),
    linearGradient({ id: 'case-lid', x1: 0, y1: 520, x2: 0, y2: 860, stops: [[0, shell.base, 1], [1, shell.lo, 1]] }),
    radialGradient({ id: 'bud', cx: 0, cy: 0, r: 120, fx: -40, fy: -40, stops: [[0, shell.hi, 1], [0.55, shell.base, 1], [1, shell.lo, 1]] }),
  ];
  const inner = dark ? '#1b1b1f' : '#d6d6d3';
  const caseShape = `<g filter="url(#hard)">`
    + `<path d="M300 860C300 640 330 520 600 520C870 520 900 640 900 860Z" fill="url(#case-lid)"/>`
    + `<path d="M336 846C336 664 362 560 600 560C838 560 864 664 864 846Z" fill="${inner}"/>`
    + `<g clip-path="url(#lid-clip)"><path d="M330 600C380 548 480 532 600 532" fill="none" stroke="#ffffff" stroke-opacity="${dark ? 0.3 : 0.8}" stroke-width="10" stroke-linecap="round" filter="url(#glint)"/></g>`
    + `<path d="M300 880H900V1090C900 1220 820 1250 600 1250C380 1250 300 1220 300 1090Z" fill="url(#case-front)"/>`
    + `<path d="M300 868C300 846 900 846 900 868V902C900 928 300 928 300 902Z" fill="${dark ? '#3c3c43' : '#e6e6e3'}"/>`
    + `<ellipse cx="470" cy="886" rx="96" ry="22" fill="${inner}"/><ellipse cx="730" cy="886" rx="96" ry="22" fill="${inner}"/>`
    + `<ellipse cx="470" cy="890" rx="70" ry="13" fill="#000000" opacity="0.35"/><ellipse cx="730" cy="890" rx="70" ry="13" fill="#000000" opacity="0.35"/>`
    + `<path d="M300 930H900" stroke="#000000" stroke-opacity="0.2" stroke-width="4"/>`
    + '<circle cx="600" cy="980" r="8" fill="#5fd38a"/>'
    + acmeLogo({ cx: 600, cy: 1110, width: 90, fill: dark ? '#8c8c95' : '#a3a3a6', transform: '' })
    + '</g>';
  const bud = ({ x, y, rotation }) => `<g transform="translate(${x} ${y}) rotate(${rotation})">`
    + `<rect x="-30" y="40" width="60" height="210" rx="30" fill="url(#bud)"/>`
    + `<ellipse cx="-92" cy="-10" rx="62" ry="54" fill="${tip}"/><ellipse cx="-110" cy="-12" rx="30" ry="26" fill="#000000" opacity="0.3"/>`
    + `<ellipse cx="0" cy="0" rx="120" ry="104" fill="url(#bud)"/>`
    + `<ellipse cx="22" cy="-6" rx="52" ry="46" fill="#000000" opacity="${dark ? 0.25 : 0.06}"/>`
    + `<circle cx="22" cy="-6" r="20" fill="${dark ? '#55555e' : '#c9c9c6'}"/>`
    + `<path d="M-70 -50C-40 -84 20 -90 60 -66" fill="none" stroke="#ffffff" stroke-opacity="${dark ? 0.35 : 0.9}" stroke-width="12" stroke-linecap="round" filter="url(#bud-glint)"/>`
    + '</g>';
  const buds = `<g filter="url(#hard)">${bud({ x: 1150, y: 720, rotation: -20 })}</g><g filter="url(#hard)">${bud({ x: 1200, y: 1040, rotation: 12 })}</g>`;
  return svgDocument({ canvas, defs, body: [contactShadow({ filterId: 'floor', cx: 820, cy: 1246, rx: 560, ry: 56, opacity: 0.35 }), `<g transform="translate(0 -80)">${caseShape}${buds}</g>`] });
}

// ---------------------------------------------------------------------------
// Manifest

const heatherTexture = {
  id: 'heather',
  opacity: 0.35,
  def: noiseTextureFilter({ id: 'heather', canvas: SQUARE, frequency: '0.012 0.35', seed: 7, contrast: 2.2 }),
};

const named = (name) => ({ ...TONES[name], name });

export const MANIFEST = [
  { file: 'acme-circles-t-shirt-black.png', canvas: SQUARE, draw: () => tShirt({ canvas: SQUARE, tone: TONES.black, view: 'front', print: circlesPrint({ tone: TONES.black }), extras: '', texture: null }) },
  { file: 'acme-circles-t-shirt-white.png', canvas: SQUARE, draw: () => tShirt({ canvas: SQUARE, tone: TONES.white, view: 'front', print: circlesPrint({ tone: TONES.white }), extras: '', texture: null }) },
  { file: 'acme-circles-t-shirt-blue.png', canvas: SQUARE, draw: () => tShirt({ canvas: SQUARE, tone: TONES.blue, view: 'front', print: circlesPrint({ tone: TONES.blue }), extras: '', texture: null }) },
  { file: 'acme-drawstring-bag-black.png', canvas: SQUARE, draw: () => drawstringBag({ canvas: SQUARE, tone: TONES.black }) },
  { file: 'acme-drawstring-bag-white.png', canvas: SQUARE, draw: () => drawstringBag({ canvas: SQUARE, tone: TONES.white }) },
  { file: 'acme-cup-black.png', canvas: SQUARE, draw: () => tumbler({ canvas: SQUARE, tone: TONES.black, finish: 'dark' }) },
  { file: 'acme-cup-white.png', canvas: SQUARE, draw: () => tumbler({ canvas: SQUARE, tone: TONES.white, finish: 'light' }) },
  { file: 'acme-mug-front.png', canvas: SQUARE, draw: () => coffeeMug({ canvas: SQUARE, view: 'front' }) },
  { file: 'acme-mug-side.png', canvas: SQUARE, draw: () => coffeeMug({ canvas: SQUARE, view: 'side' }) },
  { file: 'acme-hoodie-black.png', canvas: SQUARE, draw: () => hoodie({ canvas: SQUARE, tone: TONES.black, view: 'front' }) },
  { file: 'acme-hoodie-white.png', canvas: SQUARE, draw: () => hoodie({ canvas: SQUARE, tone: TONES.white, view: 'front' }) },
  { file: 'acme-hoodie-black-back.png', canvas: SQUARE, draw: () => hoodie({ canvas: SQUARE, tone: TONES.black, view: 'back' }) },
  { file: 'acme-baby-onesie-black.png', canvas: SQUARE, draw: () => babyOnesie({ canvas: SQUARE, tone: TONES.black }) },
  { file: 'acme-baby-onesie-white.png', canvas: SQUARE, draw: () => babyOnesie({ canvas: SQUARE, tone: TONES.white }) },
  { file: 'acme-baby-cap-black.png', canvas: SQUARE, draw: () => babyCap({ canvas: SQUARE, tone: TONES.black }) },
  { file: 'acme-baby-cap-white.png', canvas: SQUARE, draw: () => babyCap({ canvas: SQUARE, tone: TONES.white }) },
  { file: 'acme-slip-on-shoes-black.png', canvas: SQUARE, draw: () => slipOnShoes({ canvas: SQUARE, tone: named('black'), pair: false }) },
  { file: 'acme-slip-on-shoes-white.png', canvas: SQUARE, draw: () => slipOnShoes({ canvas: SQUARE, tone: named('white'), pair: false }) },
  { file: 'acme-slip-on-shoes-black-pair.png', canvas: SQUARE, draw: () => slipOnShoes({ canvas: SQUARE, tone: named('black'), pair: true }) },
  { file: 'acme-keyboard-top.png', canvas: SQUARE, draw: () => keyboard({ canvas: SQUARE, view: 'top' }) },
  { file: 'acme-keyboard-angle.png', canvas: SQUARE, draw: () => keyboard({ canvas: SQUARE, view: 'angle' }) },
  { file: 'acme-prism-t-shirt-front.png', canvas: SQUARE, draw: () => tShirt({ canvas: SQUARE, tone: TONES.white, view: 'front', print: prismPrint(), extras: '', texture: null }) },
  { file: 'acme-prism-t-shirt-back.png', canvas: SQUARE, draw: () => tShirt({ canvas: SQUARE, tone: TONES.white, view: 'back', print: acmeLogo({ cx: 800, cy: 340, width: 44, fill: TONES.white.ink, transform: '' }), extras: '', texture: null }) },
  { file: 'acme-sticker.png', canvas: SQUARE, draw: () => sticker({ canvas: SQUARE, fill: 'ink' }) },
  { file: 'acme-rainbow-sticker.png', canvas: SQUARE, draw: () => sticker({ canvas: SQUARE, fill: 'rainbow' }) },
  { file: 'acme-webcam-cover-black.png', canvas: SQUARE, draw: () => webcamCover({ canvas: SQUARE, tone: TONES.black, finish: 'dark' }) },
  { file: 'acme-webcam-cover-white.png', canvas: SQUARE, draw: () => webcamCover({ canvas: SQUARE, tone: TONES.white, finish: 'light' }) },
  { file: 'acme-cowboy-hat-front.png', canvas: SQUARE, draw: () => cowboyHat({ canvas: SQUARE, view: 'front' }) },
  { file: 'acme-cowboy-hat-side.png', canvas: SQUARE, draw: () => cowboyHat({ canvas: SQUARE, view: 'side' }) },
  { file: 'acme-dog-sweater-front.png', canvas: SQUARE, draw: () => dogSweater({ canvas: SQUARE, tone: TONES.berry, view: 'front' }) },
  { file: 'acme-dog-sweater-flat.png', canvas: SQUARE, draw: () => dogSweater({ canvas: SQUARE, tone: TONES.berry, view: 'flat' }) },
  { file: 'acme-pet-bowl.png', canvas: SQUARE, draw: () => petBowl({ canvas: SQUARE }) },
  { file: 'acme-bomber-jacket-olive.png', canvas: PORTRAIT, draw: () => bomberJacket({ canvas: PORTRAIT, tone: TONES.olive }) },
  { file: 'acme-bomber-jacket-black.png', canvas: PORTRAIT, draw: () => bomberJacket({ canvas: PORTRAIT, tone: TONES.black }) },
  { file: 'acme-geo-tote.png', canvas: SQUARE, draw: () => geoTote({ canvas: SQUARE }) },
  { file: 'acme-wireless-earbuds-black.png', canvas: SQUARE, draw: () => earbuds({ canvas: SQUARE, tone: TONES.black, finish: 'dark' }) },
  { file: 'acme-wireless-earbuds-white.png', canvas: SQUARE, draw: () => earbuds({ canvas: SQUARE, tone: TONES.white, finish: 'light' }) },
  { file: 'acme-sample-tee.png', canvas: SQUARE, draw: () => tShirt({ canvas: SQUARE, tone: TONES.heather, view: 'front', print: '', extras: sampleTag(), texture: heatherTexture }) },
];

// ---------------------------------------------------------------------------
// Rendering and validation

function contentBox({ data, width, height }) {
  let minX = width;
  let minY = height;
  let maxX = -1;
  let maxY = -1;
  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      if (data[(y * width + x) * 4 + 3] > ALPHA_VISIBLE) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  return maxX < 0 ? null : { minX, minY, maxX, maxY };
}

// Renders one manifest entry, centres the visible content (product plus its
// shadow) on the canvas with a lossless integer shift, and checks the
// invariants every fixture image must satisfy. Any violation throws.
export async function renderPng({ entry }) {
  const { width, height } = entry.canvas;
  const fail = (message) => {
    throw new Error(`${entry.file}: ${message}`);
  };
  const rendered = await sharp(Buffer.from(entry.draw()), { density: 72, failOn: 'warning', limitInputPixels: width * height })
    .ensureAlpha()
    .raw()
    .toBuffer({ resolveWithObject: true });
  if (rendered.info.width !== width || rendered.info.height !== height) fail(`rendered ${rendered.info.width}x${rendered.info.height}, expected ${width}x${height}`);
  if (rendered.info.channels !== 4) fail(`expected RGBA, got ${rendered.info.channels} channels`);
  const drawn = contentBox({ data: rendered.data, width, height });
  if (drawn === null) fail('rendered fully transparent; an SVG reference is probably broken');
  const boxWidth = drawn.maxX - drawn.minX + 1;
  const boxHeight = drawn.maxY - drawn.minY + 1;
  const content = await sharp(rendered.data, { raw: { width, height, channels: 4 } })
    .extract({ left: drawn.minX, top: drawn.minY, width: boxWidth, height: boxHeight })
    .raw()
    .toBuffer();
  const png = await sharp({ create: { width, height, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } } })
    .composite([{ input: content, raw: { width: boxWidth, height: boxHeight, channels: 4 }, left: Math.floor((width - boxWidth) / 2), top: Math.floor((height - boxHeight) / 2) }])
    .png({ compressionLevel: 9, adaptiveFiltering: true, palette: false, progressive: false })
    .toBuffer();

  const final = await sharp(png).raw().toBuffer({ resolveWithObject: true });
  if (final.info.width !== width || final.info.height !== height || final.info.channels !== 4) fail(`encoded ${final.info.width}x${final.info.height}x${final.info.channels}, expected ${width}x${height}x4`);
  if (png.length > MAX_BYTES) fail(`${png.length} bytes exceeds the ${MAX_BYTES} byte budget`);
  const box = contentBox({ data: final.data, width, height });
  const marginX = MIN_MARGIN_RATIO * width;
  const marginY = MIN_MARGIN_RATIO * height;
  if (box.minX < marginX || box.minY < marginY || box.maxX > width - marginX || box.maxY > height - marginY) {
    fail(`content box ${box.minX},${box.minY}-${box.maxX},${box.maxY} violates the ${MIN_MARGIN_RATIO * 100}% margin`);
  }
  return { png, box };
}

async function main() {
  const { values } = parseArgs({ options: { out: { type: 'string' } }, strict: true, allowPositionals: false });
  if (values.out === undefined || values.out === '') {
    throw new Error('Missing required --out <dir> (the directory that receives the generated PNGs)');
  }
  const outDir = path.resolve(values.out);
  await mkdir(outDir, { recursive: true });
  const expected = new Set(MANIFEST.map((entry) => entry.file));
  if (expected.size !== MANIFEST.length) throw new Error('Manifest contains duplicate file names');
  const foreign = (await readdir(outDir)).filter((name) => !expected.has(name));
  if (foreign.length > 0) {
    throw new Error(`Refusing to write into ${outDir}: it contains files that are not in the manifest: ${foreign.join(', ')}`);
  }
  sharp.concurrency(1);
  sharp.cache(false);
  for (const entry of MANIFEST) {
    const started = performance.now();
    const { png, box } = await renderPng({ entry });
    await writeFile(path.join(outDir, entry.file), png);
    console.log(`${entry.file} ${entry.canvas.width}x${entry.canvas.height} ${png.length} bytes box=${box.minX},${box.minY}-${box.maxX},${box.maxY} ${Math.round(performance.now() - started)}ms`);
  }
}

if (import.meta.main) {
  main().catch((error) => {
    console.error(error);
    process.exitCode = 1;
  });
}
