#!/usr/bin/env node
// Checks the colour tokens in src/assets/site.css against WCAG 2.2 AA, in both
// schemes: 4.5:1 for anything used as text, 3:1 for the form field's line.
// Hairlines (--rule) are decoration and carry no information, so they're exempt.

import { readFileSync } from 'node:fs';

const css = readFileSync(new URL('../src/assets/site.css', import.meta.url), 'utf8');

const tokens = (block) =>
  Object.fromEntries([...block.matchAll(/--([a-z]+):\s*(#[0-9a-f]{6})/gi)].map(([, key, value]) => [key, value]));

const [lightBlock, darkBlock] = css.split('@media (prefers-color-scheme: dark)');
const schemes = { light: tokens(lightBlock), dark: tokens(darkBlock.slice(0, darkBlock.indexOf('}\n}'))) };

const luminance = (hex) => {
  const [r, g, b] = [1, 3, 5]
    .map((at) => parseInt(hex.slice(at, at + 2), 16) / 255)
    .map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};

const ratio = (a, b) => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
};

// [foreground, background, minimum, where it's used]
const pairs = [
  ['ink', 'paper', 4.5, 'body text, headings'],
  ['quiet', 'paper', 4.5, 'labels, captions, notes'],
  ['paper', 'ink', 4.5, 'pressed button'],
  ['on', 'paper', 4.5, 'form: done'],
  ['attention', 'paper', 4.5, 'form: preview, status dot'],
  ['off', 'paper', 4.5, 'form: error'],
  ['quiet', 'paper', 3, 'form field line'],
  ['ink', 'card', 4.5, 'text on cards'],
  ['quiet', 'card', 4.5, 'notes on cards, disabled button'],
  ['ink', 'tint', 4.5, 'notices, closing band, draft banner'],
  ['quiet', 'tint', 4.5, 'notes in the closing band'],
  ['attention', 'tint', 4.5, 'draft banner heading'],
  ['brick', 'paper', 4.5, 'section labels'],
  ['brick', 'card', 4.5, 'question markers'],
  ['onbrick', 'brick', 4.5, 'main button, step numbers'],
  ['brick', 'onbrick', 4.5, 'the Hidden chip in the drawing'],
  ['brick', 'tint', 3, 'main button on the closing band'],
];

let failed = false;
for (const [scheme, colours] of Object.entries(schemes)) {
  for (const [fg, bg, minimum, use] of pairs) {
    if (!colours[fg] || !colours[bg]) throw new Error(`Missing --${fg} or --${bg} in the ${scheme} scheme.`);
    const value = ratio(colours[fg], colours[bg]);
    const ok = value >= minimum;
    failed ||= !ok;
    console.log(
      `${ok ? 'ok  ' : 'FAIL'} ${scheme.padEnd(5)} ${fg.padEnd(9)} on ${bg.padEnd(5)} ${value.toFixed(2).padStart(5)}:1  (needs ${minimum}:1)  ${use}`,
    );
  }
}

process.exit(failed ? 1 : 0);
