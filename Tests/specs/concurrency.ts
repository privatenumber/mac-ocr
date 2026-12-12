import fs from 'node:fs';
import path from 'node:path';
import { setImmediate } from 'node:timers/promises';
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
import { importWrapper } from '../utils.ts';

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
	test('a full queue drains through four reusable processes', async () => {
		await using wrapper = await importWrapper(String.raw`#!/bin/sh
while read -r line; do
	echo "{\"result\":{\"page\":1,\"pageCount\":1,\"text\":\"$$\"}}"
done`);
		const calls = Array.from({ length: 1028 }, () => wrapper.api.ocr('small.png'));
		await expect(wrapper.api.ocr('overflow.png')).rejects.toMatchObject({
			code: 'queue_capacity_exceeded',
		});
		const results = await Promise.all(calls);
		expect(new Set(results.slice(0, 4)).size).toBe(4);
		expect(new Set(results).size).toBe(4);
	});

	test('a missing binary fails the queued batch but a later call can retry', async () => {
		await using wrapper = await importWrapper(`#!/bin/sh
read -r line
echo '{"result":{"page":1,"pageCount":1,"text":"ok"}}'`);
		const saved = `${wrapper.binaryPath}.saved`;
		fs.renameSync(wrapper.binaryPath, saved);
		const calls = Array.from({ length: 16 }, () => wrapper.api.ocr('small.png'));
		// Restore before the first error event so any queued retry would succeed.
		fs.renameSync(saved, wrapper.binaryPath);
		for (const result of await Promise.allSettled(calls)) {
			expect(result).toMatchObject({
				status: 'rejected',
				reason: {
					kind: 'spawn',
					cause: { code: 'ENOENT' },
				},
			});
		}
		expect(await wrapper.api.ocr('retry.png')).toBe('ok');
	});

	test('one failed launch leaves queued calls intact when other workers start', async () => {
		await using wrapper = await importWrapper(`#!/bin/sh
while read -r line; do
	echo '{"result":{"page":1,"pageCount":1,"text":"ok"}}'
done`);
		const saved = `${wrapper.binaryPath}.saved`;
		fs.renameSync(wrapper.binaryPath, saved);
		const failed = wrapper.api.ocr('first.png');
		fs.renameSync(saved, wrapper.binaryPath);
		const remaining = Promise.all(Array.from({ length: 4 }, () => wrapper.api.ocr('small.png')));
		await expect(failed).rejects.toMatchObject({ kind: 'spawn' });
		expect(await remaining).toStrictEqual(['ok', 'ok', 'ok', 'ok']);
	});

	test('a failed stream launch leaves queued recognition calls intact', async () => {
		await using wrapper = await importWrapper(`#!/bin/sh
while read -r line; do
	echo '{"result":{"page":1,"pageCount":1,"text":"ok"}}'
done`);
		await Promise.all(Array.from({ length: 4 }, () => wrapper.api.ocr('warm.png')));
		fs.renameSync(wrapper.binaryPath, `${wrapper.binaryPath}.saved`);
		const calls = Array.from({ length: 5 }, () => wrapper.api.ocr('small.png'));
		await Promise.all([
			expect(wrapper.api.streamOcr('stream.png').next()).rejects.toMatchObject({ kind: 'spawn' }),
			expect(Promise.all(calls)).resolves.toStrictEqual(['ok', 'ok', 'ok', 'ok', 'ok']),
		]);
	});

	test('a crashed worker is replaced while three siblings remain busy', async () => {
		await using wrapper = await importWrapper(`#!/bin/sh
while read -r line; do
	case "$line" in
		*crash.png*) exit 1 ;;
		*hold.png*) continue ;;
		*) echo '{"result":{"page":1,"pageCount":1,"text":"ok"}}' ;;
	esac
done`);
		const controller = new AbortController();
		const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(5000)]);
		const held = Promise.allSettled(Array.from({ length: 3 }, () => wrapper.api.ocr('hold.png', { signal })));
		try {
			const crash = wrapper.api.ocr('crash.png');
			const next = wrapper.api.ocr('next.png', { signal });
			await expect(crash).rejects.toMatchObject({ kind: 'runtime' });
			expect(await next).toBe('ok');
		} finally {
			controller.abort();
			await held;
		}
	});

	test('two PDF writers run while queued views count their backing store until aborted', async () => {
		await using wrapper = await importWrapper('#!/bin/sh\ncat');
		const write = wrapper.api.createSearchablePdf;
		const controller = new AbortController();
		const view = Buffer.alloc(64 * 1024 * 1024).subarray(0, 1);
		const active = [write(Buffer.from('a')), write(Buffer.from('b'))];
		const queued = write(view, { signal: controller.signal });
		const overflow = write(Buffer.from('c'));
		controller.abort();
		const replacement = write(Buffer.from('d'));
		await expect(queued).rejects.toMatchObject({ kind: 'abort' });
		await expect(overflow).rejects.toMatchObject({ code: 'queue_capacity_exceeded' });
		const results = await Promise.all([...active, replacement]);
		expect(results.map(bytes => Buffer.from(bytes).toString())).toStrictEqual(['a', 'b', 'd']);
	});

	test('language queries share a process only during a matching request', async () => {
		await using wrapper = await importWrapper('#!/bin/sh\necho "$$"');
		const query = wrapper.api.supportedLanguages;
		const [first, second, fast] = await Promise.all([
			query(), query({ fast: false }), query({ fast: true }),
		]);
		expect(first).toStrictEqual(second);
		expect(first).not.toBe(second);
		expect(first).not.toStrictEqual(fast);
		expect(await query()).not.toStrictEqual(first);
	});

	test('paused streams leave OCR available and abort frees a slot without advancing', async () => {
		const controller = new AbortController();
		const input = readFixture('multipage.pdf');
		const streams = Array.from({ length: 4 }, (_, index) => streamOcr(input, {
			signal: index === 0 ? controller.signal : undefined,
		}));
		try {
			await Promise.all(streams.map(stream => stream.next()));
			await expect(streamOcr(input).next()).rejects.toMatchObject({
				code: 'queue_capacity_exceeded',
			});
			expect(await ocr(readFixture('hello.png'), { signal: AbortSignal.timeout(5000) })).toContain('Hello World');
			controller.abort();
			const signal = AbortSignal.timeout(5000);
			for (;;) {
				try {
					const pages = await Array.fromAsync(streamOcr(input, { signal }));
					expect(pages.length).toBe(3);
					break;
				} catch (error) {
					if (!(error instanceof MacOcrError) || error.code !== 'queue_capacity_exceeded') {
						throw error;
					}
					await setImmediate();
				}
			}
		} finally {
			await Promise.all(streams.map(stream => stream.return(undefined)));
		}
	});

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
