import { describe, expect, test } from 'manten';
import { detectOrientation, ocr } from '../../src/index.ts';
import { servicePidForTesting, stopService } from '../../src/service.ts';
import { fixtureData } from '../utils.ts';

await describe('detectOrientation', () => {
	test('distinguishes upright from unknown on the shared OCR worker', async () => {
		await stopService();
		const image = new Uint8Array(fixtureData('hello.png'));
		const original = image.slice();
		expect(await ocr(image)).toContain('Hello World');
		const pid = servicePidForTesting();
		expect(await detectOrientation(image, { languages: ['en-us'] })).toBe(0);
		expect(image).toStrictEqual(original);
		expect(await detectOrientation(fixtureData('empty.png'))).toBe(null);
		expect(servicePidForTesting()).toBe(pid);
	});

	test('reports unsupported languages and malformed images', async () => {
		const unsupported = detectOrientation(fixtureData('hello.png'), { languages: ['klingon'] });
		expect(await unsupported.catch((error: unknown) => error)).toMatchObject({
			kind: 'usage',
			code: 'usage_error',
		});
		const invalid = detectOrientation(Buffer.from('invalid'));
		expect(await invalid.catch((error: unknown) => error)).toMatchObject({
			kind: 'runtime',
			code: 'batch_failed',
		});
	});

	test('aborts before and during recognition and recovers', async () => {
		const image = fixtureData('hello.png');
		const cancelled = detectOrientation(image, { signal: AbortSignal.abort() });
		expect(await cancelled.catch((error: unknown) => error)).toMatchObject({ kind: 'abort' });
		const controller = new AbortController();
		const active = detectOrientation(image, { signal: controller.signal });
		controller.abort();
		expect(await active.catch((error: unknown) => error)).toMatchObject({ kind: 'abort' });
		expect(await detectOrientation(image)).toBe(0);
	});
}, { parallel: false });
