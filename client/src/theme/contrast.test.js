// WCAG AA guard for the design tokens in index.css: every text/background pair the UI
// uses must keep its contrast ratio, in both themes. Translucent tokens (glass surfaces,
// muted text) are composited over the canvas first, the way the browser draws them.
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { describe, expect, test } from 'vitest';

const css = readFileSync(path.join(import.meta.dirname, '..', 'index.css'), 'utf8').replace(
  /\/\*[\s\S]*?\*\//g,
  '',
);

function tokens(selector) {
  const start = css.indexOf(`\n${selector} {`);
  if (start === -1) throw new Error(`no ${selector} block in index.css`);
  const body = css.slice(start, css.indexOf('}', start));
  return Object.fromEntries(
    [...body.matchAll(/--([\w-]+):\s*([^;]+);/g)].map((m) => [m[1], m[2].trim()]),
  );
}

function parse(colour) {
  let m = colour.match(/^#([0-9a-f]{6})$/i);
  if (m) return [0, 2, 4].map((i) => parseInt(m[1].slice(i, i + 2), 16)).concat(1);
  m = colour.match(/^rgb\((\d+) (\d+) (\d+) \/ ([\d.]+)\)$/);
  if (m) return [+m[1], +m[2], +m[3], +m[4]];
  throw new Error(`unsupported colour: ${colour}`);
}

/** Draws `top` (maybe translucent) over an opaque `bottom` [r, g, b]. */
function over(top, bottom) {
  const [r, g, b, a] = parse(top);
  return [r * a + bottom[0] * (1 - a), g * a + bottom[1] * (1 - a), b * a + bottom[2] * (1 - a)];
}

function luminance(rgb) {
  const [r, g, b] = rgb.map((v) => {
    const c = v / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

function ratio(a, b) {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

const light = tokens(':root');
const themes = { light, dark: { ...light, ...tokens('.dark') } };

describe.each(Object.entries(themes))('%s theme', (name, t) => {
  const canvas = parse(t.canvas).slice(0, 3);
  const surface = over(t.surface, canvas);
  const inputBg = over(t['surface-muted'], canvas);
  const solid = (token) => parse(t[token]).slice(0, 3);
  const link = name === 'dark' ? 'brand-400' : 'brand-600';

  test.each([
    // [what, foreground, background, minimum]
    ['text on canvas', over(t.fg, canvas), canvas, 4.5],
    ['text on glass surface', over(t.fg, surface), surface, 4.5],
    ['muted text on surface', over(t['fg-muted'], surface), surface, 4.5],
    ['text on menus / toasts (popover)', over(t.fg, solid('popover')), solid('popover'), 4.5],
    ['muted text on menus / toasts', over(t['fg-muted'], solid('popover')), solid('popover'), 4.5],
    ['subtle text on surface', over(t['fg-subtle'], surface), surface, 4.5],
    ['muted text on inputs / hover rows', over(t['fg-muted'], inputBg), inputBg, 4.5],
    ['button text on primary', solid('on-primary'), solid('primary'), 4.5],
    ['button text on primary hover', solid('on-primary'), solid('primary-hover'), 4.5],
    ['link text on canvas', solid(link), canvas, 4.5],
    ['white text on brand-600 (gradient panels)', [255, 255, 255], solid('brand-600'), 4.5],
    ['white text on accent-600 (gradient panels)', [255, 255, 255], solid('accent-600'), 4.5],
    ['danger text on surface', solid('danger'), surface, 4.5],
    ['white text on danger buttons', [255, 255, 255], solid('danger-solid'), 4.5],
    ['input border against the canvas (WCAG 1.4.11)', over(t['border-strong'], canvas), canvas, 3],
    ['focus outline against the canvas', solid('focus'), canvas, 3],
  ])('%s', (_what, fg, bg, min) => {
    expect(ratio(fg, bg)).toBeGreaterThanOrEqual(min);
  });
});
