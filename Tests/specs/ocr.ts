import os from 'node:os';
import { describe, test, expect } from 'manten';
import {
	ocr, markdown, textRegions, MacOcrError,
} from '../../src/index.ts';
import { fixtureData } from '../utils.ts';

// Main-thread `ocr()` serializes Vision requests through its shared service.
await describe('ocr', () => {
	test('accepts paths and file URLs, with explicit page and layout selection', async () => {
		const pdf = new URL('../fixtures/multipage.pdf', import.meta.url);
		expect(await ocr(pdf, { page: 2 })).toBe('Page Two');
		await expect(ocr(pdf, { page: 4 })).rejects.toMatchObject({ kind: 'usage' });
		await expect(ocr(pdf, { page: 0 })).rejects.toThrow(RangeError);
		expect(await ocr('Tests/fixtures/hello.png')).toBe('Hello World');
		if (Number(os.release().split('.')[0]) >= 25) {
			expect(await ocr('Tests/fixtures/hello.png', { format: markdown() })).toContain('Hello World');
		}
	});

	test('returns normalized regions and opts into words and additional readings', async () => {
		const input = fixtureData('hello.png');
		const [page] = await ocr(input, { format: textRegions() });
		expect(page).toMatchObject({
			page: 1,
			pageCount: 1,
			width: 400,
			height: 100,
			text: 'Hello World',
		});
		const [region] = page.regions;
		expect(region.confidence).toBeGreaterThan(0);
		expect(region.words).toBeUndefined();
		expect(region.alternatives).toBeUndefined();
		const [detailed] = await ocr(input, {
			format: textRegions({
				includeWordBounds: true,
				alternatives: 2,
			}),
		});
		const [line] = detailed.regions;
		expect(line.words?.map(word => word.text)).toEqual(['Hello', 'World']);
		for (const bounds of [region.bounds, line.words![0].bounds]) {
			expect(bounds.x).toBeGreaterThanOrEqual(0);
			expect(bounds.y).toBeGreaterThanOrEqual(0);
			expect(bounds.x + bounds.width).toBeLessThanOrEqual(1);
			expect(bounds.y + bounds.height).toBeLessThanOrEqual(1);
		}
		expect(line.alternatives!.length).toBeLessThanOrEqual(2);
		expect(line.alternatives![0].text).not.toBe(line.text);
		const format = textRegions({ alternatives: 10 });
		await expect(ocr(input, { format })).rejects.toThrow(RangeError);
	});

	test('empty image returns no text', async () => {
		const input = fixtureData('empty.png');
		expect(await ocr(input)).toBe('');
		const [page] = await ocr(input, { format: textRegions() });
		expect(page.regions).toHaveLength(0);
	});

	test('accepts Buffer, Uint8Array, and ArrayBuffer', async () => {
		const buffer = fixtureData('hello.png');
		const uint8 = new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength);
		const arrayBuffer = buffer.buffer.slice(
			buffer.byteOffset,
			buffer.byteOffset + buffer.byteLength,
		);

		const fromBuffer = await ocr(buffer);
		expect(fromBuffer).toContain('Hello World');
		const fromUint8 = await ocr(uint8);
		expect(fromUint8).toContain('Hello World');
		const fromArrayBuffer = await ocr(arrayBuffer as ArrayBuffer);
		expect(fromArrayBuffer).toContain('Hello World');
	});

	test('rejects invalid input', async () => {
		await expect(ocr(42 as never)).rejects.toThrow(/Buffer, Uint8Array, or ArrayBuffer/);
	});

	test('fast option', async () => {
		const result = await ocr(fixtureData('hello.png'), { fast: true });
		expect(result).toContain('Hello World');
	});

	test('languages option', async () => {
		const result = await ocr(fixtureData('hello.png'), { languages: ['en-US'] });
		expect(result).toContain('Hello World');
	});

	test('customWords option', async () => {
		const result = await ocr(fixtureData('hello.png'), { customWords: ['Hello'] });
		expect(result).toContain('Hello World');
	});

	test('languageCorrection: false', async () => {
		const result = await ocr(fixtureData('hello.png'), { languageCorrection: false });
		expect(result).toContain('Hello World');
	});

	test('regionOfInterest restricts recognition', async () => {
		const full = await ocr(fixtureData('hello.png'), {
			regionOfInterest: {
				x: 0,
				y: 0,
				width: 1,
				height: 1,
			},
		});
		const topStrip = await ocr(fixtureData('hello.png'), { regionOfInterest: [0, 0, 1, 0.05] });
		expect(full).toContain('Hello World');
		expect(topStrip).not.toContain('Hello World');
	});

	// Covers encrypted-PDF handling through the main-thread API and real binary.
	test('password unlocks an encrypted PDF', async () => {
		const result = await ocr(fixtureData('encrypted.pdf'), { password: 'secret' });
		expect(result).toContain('Hello World');
	});

	test('encrypted PDF without a password throws a runtime MacOcrError', async () => {
		const error = await ocr(fixtureData('encrypted.pdf')).catch((error_: unknown) => error_);
		expect(error).toBeInstanceOf(MacOcrError);
		expect((error as MacOcrError).kind).toBe('runtime');
		expect((error as MacOcrError).message).toMatch(/^PDF is password protected/);
	});

	test('wrong password throws a runtime MacOcrError with the envelope mapped', async () => {
		const error = await ocr(fixtureData('encrypted.pdf'), { password: 'wrong' }).catch((error_: unknown) => error_);
		expect(error).toBeInstanceOf(MacOcrError);
		const macOcrError = error as MacOcrError;
		expect(macOcrError.kind).toBe('runtime');
		expect(macOcrError.message).toMatch(/^Incorrect password/);
		// Pin the full envelope→MacOcrError mapping once, end to end. The OCR
		// command reports per-input failures through its batch envelope
		// (RootCommand.swift), while the specific message comes from stderr.
		expect(macOcrError.code).toBe('batch_failed');
		expect(macOcrError.exitCode).toBe(1);
		expect(macOcrError.stderr).toContain('Incorrect password');
	});
});
