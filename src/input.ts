import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { toBuffer } from './process.ts';
import type { Input } from './types.ts';

export const localPath = (input: string | URL): string => {
	const value = input instanceof URL ? fileURLToPath(input) : input;
	if (typeof value !== 'string' || !value || value.includes('\0') || !value.isWellFormed()) {
		throw new TypeError('Expected a non-empty local file path.');
	}
	return path.resolve(value);
};

export const normalizeInput = (input: Input): string | Buffer => (
	typeof input === 'string' || input instanceof URL ? localPath(input) : toBuffer(input)
);

export const inputSize = (source: string | Buffer): number => (
	typeof source === 'string' ? Buffer.byteLength(source) : source.buffer.byteLength
);
