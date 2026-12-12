#!/bin/bash
set -euo pipefail

consumer=$(mktemp -d)
trap 'rm -rf "$consumer"' EXIT
npm install --prefix "$consumer" --ignore-scripts --no-audit --no-fund "$1"
cp Tests/quality/fixtures/{table.png,two-column-pages.pdf} "$consumer"
cd "$consumer"

sw_vers
uname -m
node --version
cli=node_modules/.bin/mac-ocr
"$cli" --version
"$cli" table.png | grep -i Pencils
"$cli" two-column-pages.pdf | grep -i Garden
"$cli" skills --install claude
cmp .claude/skills/mac-ocr/SKILL.md node_modules/mac-ocr/skills/mac-ocr/SKILL.md
"$cli" skills --uninstall claude
test ! -e .claude/skills/mac-ocr

if (( $(sw_vers -productVersion | cut -d. -f1) >= 26 )); then
	"$cli" table.png --format markdown | grep -Ei '\| *Pencils *\|'
else
	if "$cli" table.png --format markdown 2>error.txt; then
		exit 1
	fi
	grep -F 'Markdown format requires macOS 26 or later' error.txt
fi

node --input-type=module <<'NODE'
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { createSearchablePdf, detectOrientation, ocr, streamOcr, textRegions } from 'mac-ocr';

assert.match(await ocr('table.png'), /Pencils/i);
assert.equal(await detectOrientation(await fs.readFile('table.png')), 0);
const [page] = await ocr('table.png', { format: textRegions() });
assert.ok(page.regions.some(region => /Pencils/i.test(region.text)));

const pages = await Array.fromAsync(streamOcr('two-column-pages.pdf'));
assert.deepEqual(pages.map(item => item.page), [1, 2]);
assert.match(pages[0].text, /Garden/i);
assert.match(pages[1].text, /Harbor/i);

const options = { output: 'searchable.pdf', overwrite: false };
await createSearchablePdf('table.png', options);
await assert.rejects(createSearchablePdf('table.png', options), { code: 'output_exists' });
assert.equal((await fs.readFile('searchable.pdf')).toString('ascii', 0, 5), '%PDF-');
NODE
