import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import spawn from 'nano-spawn';

export type ScenarioResult = {
	name: string;
	operations: number;
	totalMs: number;
	perOpMs: number;
	medianOpMs?: number;
	p95OpMs?: number;
	nodeRssMb?: number;
	outputBytes?: number;
};

export type BenchmarkReport = {
	timestamp: string;
	gitCommit: string;
	binarySha256: string;
	host: {
		platform: NodeJS.Platform;
		arch: string;
		cpuCount: number;
		nodeVersion: string;
	};
	scenarios: ScenarioResult[];
};

export const repositoryRoot = fileURLToPath(new URL('..', import.meta.url));
export const binaryPath = fileURLToPath(new URL('../bin/mac-ocr', import.meta.url));
export const fixturesDirectory = fileURLToPath(new URL('../Tests/fixtures', import.meta.url));

export const readFixture = (name: string) => fs.readFile(path.join(fixturesDirectory, name));

export const percentile = (sorted: number[], ratio: number): number => {
	const index = Math.min(sorted.length - 1, Math.floor((sorted.length - 1) * ratio));
	return sorted[index] ?? 0;
};

export const round1 = (value: number): number => Math.round(value * 10) / 10;

export const gitCommit = async (): Promise<string> => {
	try {
		const { stdout } = await spawn('git', ['rev-parse', '--short', 'HEAD'], {
			cwd: repositoryRoot,
			stdin: 'ignore',
		});
		return stdout.trim();
	} catch {
		return 'unknown';
	}
};

export const fileSha256 = async (filePath: string): Promise<string> => {
	const bytes = await fs.readFile(filePath);
	return crypto.createHash('sha256').update(bytes).digest('hex');
};
