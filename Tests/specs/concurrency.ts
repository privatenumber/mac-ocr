import fs from 'node:fs';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { describe, expect, test } from 'manten';
import spawn from 'nano-spawn';
import {
	MacOcrError,
	createSearchablePdf,
	ocr,
	streamOcr,
	textRegions,
} from '../../src/index.ts';

const binaryPath = fileURLToPath(new URL('../../bin/mac-ocr', import.meta.url));
const fixturesDirectory = fileURLToPath(new URL('../fixtures', import.meta.url));
const indexModuleUrl = pathToFileURL(fileURLToPath(new URL('../../src/index.ts', import.meta.url))).href;

const readFixture = (name: string): Buffer => fs.readFileSync(path.join(fixturesDirectory, name));

/**
 * Implementation-agnostic behavioral tests for concurrent and multi-process OCR.
 * Exercises only the public Node API and CLI binary so refactors to the internal
 * scheduling or process-reuse strategy cannot silently regress user-visible guarantees.
 */
await describe('concurrency', async () => {
	test('a parallel burst of mixed calls all resolve correctly', async () => {
		const hello = readFixture('hello.png');
		const multipage = readFixture('multipage.pdf');

		const [pages, pdf, ...singles] = await Promise.all([
			Array.fromAsync(streamOcr(multipage)),
			createSearchablePdf(hello),
			...Array.from({ length: 6 }, () => ocr(hello)),
		]);

		for (const result of singles) {
			expect(result).toContain('Hello World');
		}
		expect(pages.map(page => page.page)).toEqual([1, 2, 3]);
		expect(Buffer.from(pdf.subarray(0, 5)).toString('utf8')).toBe('%PDF-');
	});

	test('high-concurrency burst isolates results across distinct inputs', async () => {
		const hello = readFixture('hello.png');
		const documentPhoto = readFixture('document-photo.png');
		const empty = readFixture('empty.png');

		const schedule = Array.from({ length: 24 }, (_, index) => {
			const slot = index % 3;
			if (slot === 0) {
				return {
					bytes: hello,
					expected: 'Hello World',
					width: 400,
					height: 100,
				};
			}
			if (slot === 1) {
				return {
					bytes: empty,
					expected: '',
					width: 200,
					height: 100,
				};
			}
			return {
				bytes: documentPhoto,
				expected: 'Hello World',
				width: 600,
				height: 800,
			};
		});

		const format = textRegions();
		const results = await Promise.all(schedule.map(item => ocr(item.bytes, { format })));
		for (const [index, [result]] of results.entries()) {
			const { expected, width, height } = schedule[index]!;
			expect(result.width).toBe(width);
			expect(result.height).toBe(height);
			if (expected === '') {
				expect(result.text).toBe('');
			} else {
				expect(result.text).toContain(expected);
			}
		}
	});

	test('aborting active and queued calls mid-burst rejects only aborted calls while siblings succeed', async () => {
		const documentPhoto = readFixture('document-photo.png');
		const activeController = new AbortController();
		const queuedController = new AbortController();

		const calls = Array.from({ length: 8 }, (_, index) => {
			if (index === 0) {
				return ocr(documentPhoto, { signal: activeController.signal });
			}
			if (index === 4) {
				return ocr(documentPhoto, { signal: queuedController.signal });
			}
			return ocr(documentPhoto);
		});

		const settledPromise = Promise.allSettled(calls);

		// Abort queued work immediately and abort index 0 after it has entered active work.
		queuedController.abort();
		await delay(10);
		activeController.abort();

		const settled = await settledPromise;
		for (const [index, outcome] of settled.entries()) {
			if (index === 0 || index === 4) {
				expect(outcome.status).toBe('rejected');
				if (outcome.status === 'rejected') {
					expect(outcome.reason).toBeInstanceOf(MacOcrError);
					expect((outcome.reason as MacOcrError).kind).toBe('abort');
				}
			} else {
				expect(outcome.status).toBe('fulfilled');
				if (outcome.status === 'fulfilled') {
					expect(outcome.value).toContain('Hello World');
				}
			}
		}
	});

	test('multiple independent CLI processes succeed concurrently', async () => {
		const documentPhotoPath = path.join(fixturesDirectory, 'document-photo.png');
		const multipagePath = path.join(fixturesDirectory, 'multipage.pdf');

		const results = await Promise.all(
			Array.from({ length: 12 }, (_, index) => spawn(
				binaryPath,
				[index % 3 === 0 ? multipagePath : documentPhotoPath],
				{
					stdin: 'ignore',
					timeout: 30_000,
				},
			)),
		);

		for (const [index, result] of results.entries()) {
			if (index % 3 === 0) {
				expect(result.stdout).toContain('Page One');
				expect(result.stdout).toContain('Page Three');
			} else {
				expect(result.stdout).toContain('Hello World');
			}
		}
	});

	test('Node process exits cleanly after ocr() settles without hanging', async () => {
		const helloPath = path.join(fixturesDirectory, 'hello.png');
		const script = [
			'import fs from \'node:fs/promises\';',
			`import { ocr } from ${JSON.stringify(indexModuleUrl)};`,
			`const bytes = await fs.readFile(${JSON.stringify(helloPath)});`,
			'const first = await ocr(bytes);',
			'const second = await ocr(bytes);',
			'if (!first.includes(\'Hello World\') || !second.includes(\'Hello World\')) {',
			'  throw new Error(\'Unexpected OCR text\');',
			'}',
		].join('\n');

		await spawn(process.execPath, ['--input-type=module', '-e', script], {
			stdin: 'ignore',
			timeout: 15_000,
		});
	});
}, { parallel: false });
