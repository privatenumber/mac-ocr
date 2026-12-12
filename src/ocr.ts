import { ocrWithService, streamWithService } from './service.ts';
import type {
	Input, Inputs, MarkdownFormat, OcrOptions, StreamPage, TextRegionsFormat, TextRegionsPage,
} from './types.ts';

export const markdown = (): MarkdownFormat => ({ type: 'markdown' });
export const textRegions = (options?: Omit<TextRegionsFormat, 'type'>): TextRegionsFormat => ({
	...options,
	type: 'textRegions',
});

type RegionOptions = OcrOptions & { format: TextRegionsFormat };
type TextOptions = OcrOptions & { format?: MarkdownFormat };

export function ocr(input: Input, options: RegionOptions): Promise<TextRegionsPage[]>;
export function ocr(input: Input, options?: TextOptions): Promise<string>;
export function ocr(input: Input, options?: OcrOptions): Promise<string | TextRegionsPage[]>;
// eslint-disable-next-line pvtnbr/prefer-arrow-functions -- TypeScript overload implementation
export function ocr(input: Input, options?: OcrOptions) {
	return ocrWithService(input, options);
}

export function streamOcr(
	inputs: Inputs,
	options: RegionOptions,
): AsyncGenerator<StreamPage & TextRegionsPage>;
export function streamOcr(inputs: Inputs, options?: OcrOptions): AsyncGenerator<StreamPage>;
// eslint-disable-next-line pvtnbr/prefer-arrow-functions -- TypeScript overload implementation
export function streamOcr(inputs: Inputs, options?: OcrOptions) {
	return streamWithService(inputs, options);
}
