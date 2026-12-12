import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { inputSize, localPath, normalizeInput } from './input.ts';
import { createQueue } from './queue.ts';
import { buildArgs } from './args.ts';
import { MacOcrError } from './errors.ts';
import { collectStdout, spawnBinary, waitForExit } from './process.ts';
import type { Input, SearchablePdfOptions } from './types.ts';

const flagArgument = (flag: string, enabled?: boolean): string[] => (
	enabled ? [flag] : []
);

const valueArgument = (flag: string, value?: number | string): string[] => (
	value === undefined ? [] : [flag, String(value)]
);

const buildSearchablePdfArgs = (options?: SearchablePdfOptions): string[] => [
	'searchable-pdf',
	...buildArgs(options),
	...flagArgument('--no-overwrite', options?.overwrite === false),
	...flagArgument('--ocr-all-pages', options?.ocrAllPages),
	...valueArgument('--image-quality', options?.imageQuality),
	...valueArgument('--image-page-dpi', options?.imagePageDpi),
	...valueArgument('--image-downsample-dpi', options?.imageDownsampleDpi),
	...valueArgument('--ocr-strategy', options?.ocrStrategy),
];

const checkAborted = (signal?: AbortSignal) => {
	if (signal?.aborted) {
		throw new MacOcrError('mac-ocr searchable-pdf was aborted', { kind: 'abort' });
	}
};

const destinationStat = async (outputPath: string) => {
	try {
		return await fs.stat(outputPath);
	} catch (error) {
		if ((error as NodeJS.ErrnoException).code !== 'ENOENT') {
			throw error;
		}
	}
};

type PdfInput = Input | readonly Input[];
const queue = createQueue('searchable-pdf', [{}, {}]);

export function createSearchablePdf(
	input: PdfInput,
	options: SearchablePdfOptions & { output: string | URL },
): Promise<void>;
export function createSearchablePdf(
	input: PdfInput,
	options?: SearchablePdfOptions & { output?: undefined },
): Promise<Uint8Array>;
export function createSearchablePdf(
	input: PdfInput,
	options: SearchablePdfOptions,
): Promise<Uint8Array | void>;
export async function createSearchablePdf(
	input: PdfInput,
	options: SearchablePdfOptions = {},
): Promise<Uint8Array | void> {
	if (arguments.length > 2 || 'inputPath' in options || 'outputPath' in options) {
		throw new TypeError('Expected createSearchablePdf(input, { output })');
	}
	if (options.overwrite !== undefined && (options.output === undefined || typeof options.overwrite !== 'boolean')) {
		throw new TypeError('Expected a boolean overwrite option with file output.');
	}
	const { signal } = options;
	const password = options.password || process.env.MAC_OCR_PDF_PASSWORD;
	checkAborted(signal);
	const output = options.output === undefined ? undefined : localPath(options.output);
	const sources = Array.from(Array.isArray(input) ? input : [input], normalizeInput);
	if (sources.length === 0) {
		throw new TypeError('Expected at least one image or PDF.');
	}
	const args = buildSearchablePdfArgs(options);
	const size = sources.reduce((total, source) => total + inputSize(source), 0);
	return queue.run(size, signal, () => writePdf(sources, args, output, password, signal));
}

const writePdf = async (
	sources: (string | Buffer)[],
	args: string[],
	output?: string,
	password?: string,
	signal?: AbortSignal,
) => {
	if (output) {
		const destination = await destinationStat(output);
		for (const source of sources) {
			if (typeof source === 'string') {
				const stat = await fs.stat(source);
				if (source === output
					|| (destination && stat.dev === destination.dev && stat.ino === destination.ino)) {
					throw new TypeError('Input and output paths must refer to different files.');
				}
			}
		}
	}
	const merge = sources.length > 1;
	if (merge) {
		args.push('--merge');
	}
	args.push(...output ? ['--output-file', output] : ['-o', '-'], '--');
	// Native merge takes ordered paths. Only materialize byte inputs for that route.
	let directory: string | undefined;
	try {
		for (const [index, source] of sources.entries()) {
			if (typeof source === 'string') {
				args.push(source);
			} else if (merge) {
				directory ??= await fs.mkdtemp(path.join(os.tmpdir(), 'mac-ocr-'));
				const file = path.join(directory, String(index));
				checkAborted(signal);
				await fs.writeFile(file, source);
				args.push(file);
			} else {
				args.push('-');
			}
		}
		checkAborted(signal);
		const spawned = spawnBinary(args, {
			input: !merge && Buffer.isBuffer(sources[0]) ? sources[0] : undefined,
			signal,
			password,
		});
		if (!output) {
			return await collectStdout(spawned, 'mac-ocr searchable-pdf');
		}
		spawned.proc.stdout.resume();
		await waitForExit(spawned, 'mac-ocr searchable-pdf');
	} finally {
		if (directory) {
			await fs.rm(directory, {
				recursive: true,
				force: true,
			});
		}
	}
};
