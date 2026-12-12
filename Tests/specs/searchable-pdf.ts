import { describe, test, expect } from 'manten';
import { createFixture } from 'fs-fixture';
import { createSearchablePdf, MacOcrError, ocr } from '../../src/index.ts';
import { fixtureData } from '../utils.ts';

const pdfHeader = (bytes: Uint8Array): string => Buffer.from(bytes.subarray(0, 5)).toString('utf8');

await describe('createSearchablePdf', () => {
	test('refuses to replace existing files for single and merged output', async () => {
		await using fixture = await createFixture({});
		const output = fixture.getPath('out.pdf');
		const image = fixtureData('hello.png');
		await createSearchablePdf(image, {
			output,
			overwrite: false,
		});
		expect(await ocr(output)).toBe('Hello World');
		await fixture.writeFile('out.pdf', 'previous output');
		for (const input of [image, [image, image]]) {
			await expect(createSearchablePdf(input, {
				output,
				overwrite: false,
			}))
				.rejects.toMatchObject({
					kind: 'runtime',
					code: 'output_exists',
				});
			expect(await fixture.readFile('out.pdf', 'utf8')).toBe('previous output');
			expect(await fixture.readdir('.')).toStrictEqual(['out.pdf']);
		}
	});

	test('merges paths and bytes in order into a literal file', async () => {
		await using fixture = await createFixture({});
		const output = fixture.getPath('[name].pdf');
		const image = fixtureData('hello.png');
		await createSearchablePdf(image, { output });
		expect(await ocr(output)).toBe('Hello World');
		const pdf = new URL('../fixtures/multipage.pdf', import.meta.url);
		await createSearchablePdf([image, pdf], { output });
		expect(await ocr(output)).toBe('Hello World\n\nPage One\n\nPage Two\n\nPage Three');
		const original = await fixture.readFile('[name].pdf');
		await expect(createSearchablePdf([image, output], { output })).rejects.toThrow(TypeError);
		await expect(createSearchablePdf([image, Buffer.from('invalid')], { output }))
			.rejects.toMatchObject({ kind: 'runtime' });
		expect(await fixture.readFile('[name].pdf')).toStrictEqual(original);
	});

	test('produces a PDF from an image', async () => {
		const pdf = await createSearchablePdf(fixtureData('hello.png'));
		expect(pdf).toBeInstanceOf(Uint8Array);
		expect(pdfHeader(pdf)).toBe('%PDF-');
		expect(pdf.length).toBeGreaterThan(0);
	});

	test('produces a PDF from a multi-page PDF', async () => {
		const pdf = await createSearchablePdf(fixtureData('multipage.pdf'));
		expect(pdfHeader(pdf)).toBe('%PDF-');
	});

	test('forwards options', async () => {
		const pdf = await createSearchablePdf(fixtureData('hello.png'), { fast: true });
		expect(pdfHeader(pdf)).toBe('%PDF-');
	});

	test('forwards ocrAllPages', async () => {
		const pdf = await createSearchablePdf(fixtureData('hello.png'), { ocrAllPages: true });
		expect(pdfHeader(pdf)).toBe('%PDF-');
	});

	test('rejects invalid bytes', async () => {
		const error = await createSearchablePdf(Buffer.from('not an image')).catch((error_: unknown) => error_);
		expect(error).toBeInstanceOf(MacOcrError);
		expect((error as MacOcrError).kind).toBe('runtime');
	});

	test('writes a local file atomically to a literal path and preserves input', async () => {
		const original = fixtureData('hello.png');
		await using fixture = await createFixture({ '--scan [image].png': original });
		const input = fixture.getPath('--scan [image].png');
		const output = fixture.getPath('nested/[name] output.pdf');
		expect(await createSearchablePdf(input, {
			output,
			ocrStrategy: 'standard',
		})).toBeUndefined();
		expect(pdfHeader(await fixture.readFile('nested/[name] output.pdf'))).toBe('%PDF-');
		expect(await fixture.readFile('--scan [image].png')).toStrictEqual(original);
		await fixture.writeFile('nested/[name] output.pdf', 'previous output');
		await fixture.writeFile('invalid.png', 'invalid');
		await expect(createSearchablePdf(fixture.getPath('invalid.png'), {
			output,
		})).rejects.toMatchObject({ kind: 'runtime' });
		expect(await fixture.readFile('nested/[name] output.pdf', 'utf8')).toBe('previous output');
		expect(await fixture.readdir('nested')).toStrictEqual(['[name] output.pdf']);
	});
}, { parallel: false });
