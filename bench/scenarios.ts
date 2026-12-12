import fs from 'node:fs/promises';
import path from 'node:path';
import { performance } from 'node:perf_hooks';
import { createFixture } from 'fs-fixture';
import spawn from 'nano-spawn';
import {
	createSearchablePdf, ocr, streamOcr, textRegions, type SearchablePdfOptions,
} from '../src/index.ts';
import {
	binaryPath,
	fixturesDirectory,
	percentile,
	round1,
	type ScenarioResult,
} from './utils.ts';

export const measureSequentialOcr = async (
	documentPhoto: Buffer,
	count: number,
): Promise<ScenarioResult> => {
	const latencies: number[] = [];
	const start = performance.now();
	for (let index = 0; index < count; index += 1) {
		const callStart = performance.now();
		const result = await ocr(documentPhoto);
		latencies.push(performance.now() - callStart);
		if (!result.includes('Hello World')) {
			throw new Error(`Unexpected sequential OCR text: ${JSON.stringify(result)}`);
		}
	}
	const totalMs = performance.now() - start;
	const sorted = latencies.slice().sort((a, b) => a - b);
	return {
		name: `ocr-sequential (n=${count})`,
		operations: count,
		totalMs: round1(totalMs),
		perOpMs: round1(totalMs / count),
		medianOpMs: round1(percentile(sorted, 0.5)),
		p95OpMs: round1(percentile(sorted, 0.95)),
		nodeRssMb: round1(process.memoryUsage.rss() / (1024 * 1024)),
	};
};

export const measureBurstOcr = async (
	inputs: {
		documentPhoto: Buffer;
		hello: Buffer;
		empty: Buffer;
	},
	count: number,
): Promise<ScenarioResult> => {
	const schedule = Array.from({ length: count }, (_, index) => {
		const slot = index % 3;
		if (slot === 0) {
			return {
				bytes: inputs.documentPhoto,
				expected: 'Hello World',
				width: 600,
				height: 800,
			};
		}
		if (slot === 1) {
			return {
				bytes: inputs.hello,
				expected: 'Hello World',
				width: 400,
				height: 100,
			};
		}
		return {
			bytes: inputs.empty,
			expected: '',
			width: 200,
			height: 100,
		};
	});

	let maxNodeRss = process.memoryUsage.rss();
	const start = performance.now();
	const results = await Promise.all(
		schedule.map(async (item) => {
			const [result] = await ocr(item.bytes, { format: textRegions() });
			const rss = process.memoryUsage.rss();
			if (rss > maxNodeRss) {
				maxNodeRss = rss;
			}
			return result;
		}),
	);
	const totalMs = performance.now() - start;

	for (const [index, result] of results.entries()) {
		const { expected, width, height } = schedule[index]!;
		if (result.width !== width || result.height !== height) {
			throw new Error(`Dimension mismatch at index ${index}: expected ${width}x${height}, got ${result.width}x${result.height}`);
		}
		if (expected === '') {
			if (result.text !== '') {
				throw new Error(`Expected empty OCR text at index ${index}, got ${JSON.stringify(result.text)}`);
			}
		} else if (!result.text.includes(expected)) {
			throw new Error(`Expected "${expected}" at index ${index}, got ${JSON.stringify(result.text)}`);
		}
	}

	return {
		name: `ocr-burst (n=${count})`,
		operations: count,
		totalMs: round1(totalMs),
		perOpMs: round1(totalMs / count),
		nodeRssMb: round1(maxNodeRss / (1024 * 1024)),
	};
};

export const measurePagesStream = async (
	multipagePdf: Buffer,
	count: number,
): Promise<ScenarioResult> => {
	const start = performance.now();
	const runs = await Promise.all(
		Array.from({ length: count }, () => Array.fromAsync(streamOcr(multipagePdf))),
	);
	const totalMs = performance.now() - start;

	for (const pages of runs) {
		if (pages.length !== 3 || !pages[0]?.text.includes('Page One') || !pages[2]?.text.includes('Page Three')) {
			throw new Error(`Unexpected streamOcr() result: ${pages.map(page => page.text).join(' | ')}`);
		}
	}

	return {
		name: `ocr-pages-burst (n=${count}x3p)`,
		operations: count * 3,
		totalMs: round1(totalMs),
		perOpMs: round1(totalMs / (count * 3)),
		nodeRssMb: round1(process.memoryUsage.rss() / (1024 * 1024)),
	};
};

export const measureSearchablePdf = async (
	inputs: {
		documentPhoto: Buffer;
		scannedPdf: Buffer;
		multipagePdf: Buffer;
	},
): Promise<ScenarioResult[]> => {
	const results: ScenarioResult[] = [];

	const runBytesCase = async (
		name: string,
		bytes: Buffer,
		options?: Omit<SearchablePdfOptions, 'output' | 'overwrite'>,
	) => {
		const start = performance.now();
		const pdf = await createSearchablePdf(bytes, options);
		const totalMs = performance.now() - start;
		if (Buffer.from(pdf.subarray(0, 5)).toString('utf8') !== '%PDF-') {
			throw new Error(`${name} did not produce a PDF header`);
		}
		results.push({
			name,
			operations: 1,
			totalMs: round1(totalMs),
			perOpMs: round1(totalMs),
			outputBytes: pdf.byteLength,
		});
	};

	await runBytesCase('searchable-pdf (image, auto)', inputs.documentPhoto, { ocrStrategy: 'auto' });
	await runBytesCase('searchable-pdf (image, standard)', inputs.documentPhoto, { ocrStrategy: 'standard' });
	await runBytesCase('searchable-pdf (scanned-200dpi.pdf)', inputs.scannedPdf);
	await runBytesCase('searchable-pdf (multipage.pdf, ocrAllPages)', inputs.multipagePdf, { ocrAllPages: true });

	await using fixture = await createFixture();
	const outputPath = fixture.getPath('document-photo.ocr.pdf');
	const inputPath = path.join(fixturesDirectory, 'document-photo.png');
	const start = performance.now();
	await createSearchablePdf(inputPath, {
		output: outputPath,
	});
	const totalMs = performance.now() - start;
	const stat = await fs.stat(outputPath);
	results.push({
		name: 'searchable-pdf (file-to-file)',
		operations: 1,
		totalMs: round1(totalMs),
		perOpMs: round1(totalMs),
		outputBytes: stat.size,
	});

	return results;
};

export const measureCliMultiprocess = async (concurrency: number): Promise<ScenarioResult> => {
	const documentPhotoPath = path.join(fixturesDirectory, 'document-photo.png');
	const multipagePath = path.join(fixturesDirectory, 'multipage.pdf');
	const start = performance.now();
	const outputs = await Promise.all(
		Array.from({ length: concurrency }, (_, index) => spawn(
			binaryPath,
			[index % 4 === 0 ? multipagePath : documentPhotoPath],
			{ stdin: 'ignore' },
		)),
	);
	const totalMs = performance.now() - start;

	for (const [index, { stdout }] of outputs.entries()) {
		const expected = index % 4 === 0 ? 'Page Three' : 'Hello World';
		if (!stdout.includes(expected)) {
			throw new Error(`CLI multiprocess output mismatch at ${index}: ${JSON.stringify(stdout)}`);
		}
	}

	return {
		name: `cli-multiprocess (p=${concurrency})`,
		operations: concurrency,
		totalMs: round1(totalMs),
		perOpMs: round1(totalMs / concurrency),
	};
};
