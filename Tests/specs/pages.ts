import { describe, test, expect } from 'manten';
import { streamOcr, textRegions } from '../../src/index.ts';
import { fixtureData } from '../utils.ts';

await describe('streamOcr', () => {
	test('pulls the next document only after the last page is consumed', async () => {
		let pulled = 0;
		async function* documents() {
			pulled += 1;
			yield new URL('../fixtures/multipage.pdf', import.meta.url);
			pulled += 1;
			yield fixtureData('hello.png');
		}
		const pages = streamOcr(documents(), { format: textRegions() });
		expect(pulled).toBe(0);
		for (const page of [1, 2, 3]) {
			expect(await pages.next()).toMatchObject({
				value: {
					inputIndex: 0,
					page,
				},
			});
			expect(pulled).toBe(1);
		}
		const [image] = await Array.fromAsync(pages);
		expect(image.inputIndex).toBe(1);
		expect(image.regions[0].text).toBe('Hello World');
		expect(pulled).toBe(2);
	});

	test('stops pulling after an invalid document', async () => {
		function* documents() {
			yield 'Tests/fixtures/hello.png';
			yield Buffer.from('invalid');
			throw new Error('unexpected read');
		}
		const pages = streamOcr(documents());
		expect(await pages.next()).toMatchObject({ value: { text: 'Hello World' } });
		await expect(pages.next()).rejects.toMatchObject({ kind: 'runtime' });
	});

	test('streams each page in order', async () => {
		const pages = [];
		for await (const page of streamOcr(fixtureData('multipage.pdf'))) {
			pages.push(page);
		}
		expect(pages.map(page => page.page)).toEqual([1, 2, 3]);
		expect(pages.every(page => page.pageCount === 3)).toBe(true);
		expect(pages[0].text).toContain('Page One');
		expect(pages[1].text).toContain('Page Two');
		expect(pages[2].text).toContain('Page Three');
	});

	test('Array.fromAsync collects every page into an array', async () => {
		const pages = await Array.fromAsync(streamOcr(fixtureData('multipage.pdf')));
		expect(pages).toHaveLength(3);
		expect(pages.map(page => page.text.split('\n')[0])).toEqual(['Page One', 'Page Two', 'Page Three']);
	});

	test('works on a single image (one page)', async () => {
		const pages = await Array.fromAsync(streamOcr(fixtureData('hello.png')));
		expect(pages).toHaveLength(1);
		expect(pages[0].text).toContain('Hello World');
	});

	test('can break out of the stream early', async () => {
		let seen = 0;
		// eslint-disable-next-line no-unreachable-loop -- break-early is the scenario under test
		for await (const _page of streamOcr(fixtureData('multipage.pdf'))) {
			seen += 1;
			break;
		}
		expect(seen).toBe(1);
	});

	test('stays exhausted after the last page', async () => {
		const pages = streamOcr(fixtureData('multipage.pdf'));
		await Array.fromAsync(pages); // consume once
		expect(await Array.fromAsync(pages)).toEqual([]);
	});

	test('is not awaitable directly (plain AsyncIterable)', () => {
		const pages = streamOcr(fixtureData('multipage.pdf'));
		expect('then' in pages).toBe(false);
		// Never iterated — no subprocess was spawned (lazy), nothing to clean up.
	});
}, { parallel: false });
