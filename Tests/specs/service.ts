import { setTimeout } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { Worker } from 'node:worker_threads';
import { describe, expect, test } from 'manten';
import { ocr } from '../../src/index.ts';
import { servicePidForTesting, stopService } from '../../src/service.ts';
import { fixtureData, importWrapper, processExists } from '../utils.ts';

await describe('service', () => {
	test('reuses one warm process across calls', async () => {
		stopService();
		const first = await ocr(fixtureData('hello.png'));
		const firstPid = servicePidForTesting();
		const second = await ocr(fixtureData('hello.png'));
		expect(first.text).toContain('Hello World');
		expect(second.text).toContain('Hello World');
		expect(firstPid).toBeGreaterThan(0);
		expect(servicePidForTesting()).toBe(firstPid);
	});

	test('preserves runtime errors and keeps the service alive', async () => {
		const first = await ocr(fixtureData('hello.png'));
		expect(first.text).toContain('Hello World');
		const pid = servicePidForTesting();
		const error = await ocr(Buffer.from('not an image')).catch((error_: unknown) => error_);
		expect(error).toMatchObject({
			kind: 'runtime',
			code: 'batch_failed',
			exitCode: 1,
		});
		expect((error as Error).message).toMatch(/^Cannot read image/);
		expect(servicePidForTesting()).toBe(pid);
		const next = await ocr(fixtureData('hello.png'));
		expect(next.text).toContain('Hello World');
	});

	test('preserves multi-page and ArgumentParser usage errors without restarting', async () => {
		const pid = servicePidForTesting();
		const multiPageError = await ocr(fixtureData('multipage.pdf')).catch((error_: unknown) => error_);
		expect(multiPageError).toMatchObject({
			kind: 'usage',
			exitCode: null,
		});
		expect((multiPageError as Error).message).toMatch(/ocr\.pages/);

		const usageError = await ocr(fixtureData('hello.png'), { confidence: 2 }).catch((error_: unknown) => error_);
		expect(usageError).toMatchObject({
			kind: 'usage',
			message: '--confidence must be between 0.0 and 1.0\nUsage: mac-ocr ocr [<options>] [<files> ...]\n  See \'mac-ocr ocr --help\' for more information.',
			stderr: 'Error: --confidence must be between 0.0 and 1.0\nUsage: mac-ocr ocr [<options>] [<files> ...]\n  See \'mac-ocr ocr --help\' for more information.',
		});
		expect(servicePidForTesting()).toBe(pid);
	});

	test('reads ambient PDF password, snapshots mutable options, and normalizes lone surrogates', async () => {
		const previous = process.env.MAC_OCR_PDF_PASSWORD;
		process.env.MAC_OCR_PDF_PASSWORD = 'secret';
		const encryptedPromise = ocr(fixtureData('encrypted.pdf'));
		if (previous === undefined) {
			delete process.env.MAC_OCR_PDF_PASSWORD;
		} else {
			process.env.MAC_OCR_PDF_PASSWORD = previous;
		}
		const encryptedResult = await encryptedPromise;
		expect(encryptedResult.text).toContain('Hello World');

		const options = { languages: ['en-US'] };
		const snapshotPromise = ocr(fixtureData('hello.png'), options);
		options.languages = ['klingon'];
		const snapshotResult = await snapshotPromise;
		expect(snapshotResult.text).toContain('Hello World');

		const surrogateResult = await ocr(fixtureData('hello.png'), { password: '\uD800' });
		expect(surrogateResult.text).toContain('Hello World');
	});

	test('respawns transparently after an unexpected crash (SIGKILL)', async () => {
		await ocr(fixtureData('hello.png'));
		const pid = servicePidForTesting()!;
		process.kill(pid, 'SIGKILL');
		const deadline = Date.now() + 2000;
		while (processExists(pid) && Date.now() < deadline) {
			await setTimeout(20);
		}
		const result = await ocr(fixtureData('hello.png'));
		expect(result.text).toContain('Hello World');
		expect(servicePidForTesting()).not.toBe(pid);
	});

	test('reports spawn failure when binary is missing', async () => {
		await using wrapper = await importWrapper(undefined, { service: true });
		const error = await wrapper.api.ocr(fixtureData('hello.png')).catch((error_: unknown) => error_);
		expect(error).toMatchObject({ kind: 'spawn' });
	});

	test('bypasses the main-thread service inside worker_threads', async () => {
		const indexUrl = pathToFileURL(new URL('../../src/index.ts', import.meta.url).pathname).href;
		const serviceUrl = pathToFileURL(new URL('../../src/service.ts', import.meta.url).pathname).href;
		const fixturePath = new URL('../fixtures/hello.png', import.meta.url).pathname;

		const [ok, workerServicePid] = await new Promise<[boolean, number | null]>(
			(resolve, reject) => {
				const worker = new Worker(`
				import fs from 'node:fs';
				import { parentPort } from 'node:worker_threads';
				import { ocr } from ${JSON.stringify(indexUrl)};
				import { servicePidForTesting } from ${JSON.stringify(serviceUrl)};
				const result = await ocr(fs.readFileSync(${JSON.stringify(fixturePath)}));
				parentPort.postMessage([result.text.includes('Hello World'), servicePidForTesting() ?? null]);
			`, { eval: true });
				worker.once('message', resolve);
				worker.once('error', reject);
			},
		);
		expect(ok).toBe(true);
		expect(workerServicePid).toBe(null);
	});
}, { parallel: false });
