import { createSearchablePdf } from '../../src/index.ts';
import type { Input, SearchablePdfOptions } from '../../src/types.ts';

// Compile-only contract: these calls must never start native work at runtime.
export const checkSignatures = (
	bytes: Input,
	options: SearchablePdfOptions,
	signal: AbortSignal,
) => {
	const pdf: Promise<Uint8Array> = createSearchablePdf(bytes, {
		...options,
		output: undefined,
	});
	const file: Promise<void> = createSearchablePdf(['scan.pdf', bytes], {
		output: 'out.pdf',
		languages: ['en-US'],
		signal,
	});
	// @ts-expect-error The destination must be a path or file URL.
	createSearchablePdf(bytes, { output: true });
	createSearchablePdf({
		// @ts-expect-error The input is separate from the output options.
		inputPath: 'scan.pdf',
		outputPath: 'out.pdf',
	});
	return {
		pdf,
		file,
	};
};
