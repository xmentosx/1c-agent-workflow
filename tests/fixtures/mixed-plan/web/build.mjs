import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { resolve, dirname } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const read = (file) => readFileSync(resolve(here, file), 'utf8').replace(/\r\n/g, '\n');
const template = read('index.html');
const marker = '/*ITL_APP*/';
if (template.split(marker).length !== 2) throw Error('Expected one script slot');
const script = [read('ui.js'), read('host.js')].join('\n');
if (/<\/script/i.test(script)) throw Error('Inline script contains a closing script tag');
const page = template.replace(marker, () => script);
const output = resolve(here, 'dist/page.html');
if (process.argv.includes('--check')) {
  if (!readFileSync(output).equals(Buffer.from(page)))
    throw Error('Stale page; run npm run build and verify the updated template');
} else {
  mkdirSync(dirname(output), { recursive: true });
  writeFileSync(output, page);
}
console.log(
  JSON.stringify({ file: 'dist/page.html', sha256: createHash('sha256').update(page).digest('hex') }),
);
