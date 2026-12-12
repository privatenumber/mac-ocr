import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { streamOcr } from '../src/index.ts';

const documents = function* () {
	for (let index = 0; index < 500; index += 1) {
		yield 'Tests/fixtures/hello.png';
		yield 'Tests/fixtures/multipage.pdf';
	}
};

const expected = ['Hello World', 'Page One', 'Page Two', 'Page Three'];
const start = performance.now();
let pages = 0;
let peakWorkerKiB = 0;
for await (const page of streamOcr(documents())) {
	assert.equal(page.inputIndex, Math.floor(pages / 4) * 2 + Number(pages % 4 !== 0));
	assert.equal(page.page, pages % 4 || 1);
	assert.equal(page.text, expected[pages % 4]);
	pages += 1;
	if (pages === 1) {
		console.log({ firstMs: performance.now() - start });
	}
	if (pages === 1 || pages % 100 === 0) {
		const processes = execFileSync('ps', ['-axo', 'ppid=,rss=,comm='], { encoding: 'utf8' });
		const worker = processes.match(new RegExp(String.raw`^\s*${process.pid}\s+(\d+)\s+.*mac-ocr$`, 'm'));
		assert.ok(worker);
		peakWorkerKiB = Math.max(peakWorkerKiB, Number(worker[1]));
		console.log({
			pages,
			workerKiB: Number(worker[1]),
			nodeKiB: process.memoryUsage.rss() / 1024,
		});
	}
}
assert.equal(pages, 2000);
console.log({
	seconds: (performance.now() - start) / 1000,
	peakWorkerKiB,
	peakNodeKiB: process.resourceUsage().maxRSS,
});
