// Renders an SVG to a PNG with a transparent background, using Playwright's
// Chromium. Used by make-icns.py; needs `npm i playwright` once.
// usage: node scripts/icon/render-svg.js in.svg out.png [size]
const { chromium } = require('playwright');
const fs = require('fs');

(async () => {
  const [input, output, sizeText] = process.argv.slice(2);
  const size = Number(sizeText || 1024);
  const svg = fs.readFileSync(input, 'utf8')
    .replace('<svg ', `<svg style="width:${size}px;height:${size}px;display:block" `);
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: size, height: size }, deviceScaleFactor: 1 });
  await page.setContent(`<html><body style="margin:0;background:transparent">${svg}</body></html>`);
  await page.screenshot({ path: output, omitBackground: true, clip: { x: 0, y: 0, width: size, height: size } });
  await browser.close();
})();
