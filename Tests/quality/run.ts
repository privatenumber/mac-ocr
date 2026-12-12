import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { cli } from 'cleye';
import { table } from 'md-pen';
import spawn from 'nano-spawn';
import { characterErrorRate, wordRecall, orderError } from './metrics.ts';

const root = fileURLToPath(new URL('../../', import.meta.url));
const fixturesDirectory = new URL('fixtures/', import.meta.url);
const binary = path.join(root, 'bin/mac-ocr');
const regressionThreshold = 0.005;

type FixtureResult = {
	text: string;
	cer: number;
	wordRecall: number;
	orderError: number;
	seconds?: number;
};

type Report = {
	environment: {
		macOS: string;
		arch: string;
		commit: string;
	};
	fixtures: Record<string, FixtureResult>;
};

const discoverFixtures = async (): Promise<string[]> => {
	const names = await fs.readdir(fixturesDirectory);
	names.sort();
	const nameSet = new Set(names);
	const inputs = new Map<string, string>();
	for (const name of names) {
		const basename = path.parse(name).name;
		if (name.endsWith('.txt')) {
			if (!inputs.has(basename) && !names.some(entry => !entry.endsWith('.txt') && path.parse(entry).name === basename)) {
				throw new Error(`Missing input for ${name}`);
			}
			continue;
		}
		const existing = inputs.get(basename);
		if (existing) {
			throw new Error(`Input basenames must be unique: ${existing} and ${name} both match ${basename}.txt`);
		}
		if (!nameSet.has(`${basename}.txt`)) {
			throw new Error(`Missing correct text for ${name}: ${basename}.txt`);
		}
		inputs.set(basename, name);
	}
	return [...inputs.values()];
};

const score = (text: string, expected: string): FixtureResult => ({
	text,
	cer: characterErrorRate(text, expected),
	wordRecall: wordRecall(text, expected),
	orderError: orderError(text, expected),
});

const extractTextLayer = async (input: string): Promise<string> => {
	await using directory = await fs.mkdtempDisposable(path.join(os.tmpdir(), 'mac-ocr-quality-'));
	const helper = fileURLToPath(new URL('pdf.swift', import.meta.url));
	const output = path.join(directory.path, 'output.pdf');
	let source = input;
	if (input.endsWith('.pdf')) {
		source = path.join(directory.path, 'scan.pdf');
		await spawn('swift', [helper, input, source]);
	}
	await spawn(binary, ['searchable-pdf', source, '-o', output]);
	const { stdout } = await spawn('swift', [helper, output]);
	return stdout;
};

const compareReports = (report: Report, baseline: Report): void => {
	if (
		report.environment.macOS !== baseline.environment.macOS
		|| report.environment.arch !== baseline.environment.arch
	) {
		process.stderr.write('Warning: baseline macOS or architecture differs from the current environment\n');
	}
	const names = new Set([...Object.keys(report.fixtures), ...Object.keys(baseline.fixtures)]);
	for (const name of [...names].sort()) {
		const current = report.fixtures[name];
		const previous = baseline.fixtures[name];
		if (!current || !previous) {
			process.stderr.write(`${name}: missing from ${current ? 'baseline' : 'current report'}\n`);
			process.exitCode = 1;
			continue;
		}
		const deltas = (['cer', 'wordRecall', 'orderError'] as const).map((metric) => {
			const diff = current[metric] - previous[metric];
			return `${metric} ${diff >= 0 ? '+' : ''}${diff.toFixed(4)}`;
		});
		process.stdout.write(`${name}: ${deltas.join(', ')}${current.text === previous.text ? '' : ' (text changed)'}\n`);
		if (
			current.cer - previous.cer > regressionThreshold
			|| previous.wordRecall - current.wordRecall > regressionThreshold
		) {
			process.exitCode = 1;
		}
	}
};

const argv = cli({
	name: 'quality',
	flags: {
		save: {
			type: String,
			description: 'Save JSON report to file path',
		},
		compare: {
			type: String,
			description: 'Compare against a saved baseline JSON report',
		},
	},
	help: {
		description: 'Measure OCR and searchable PDF text quality against fixture transcripts',
	},
});

const baseline = argv.flags.compare
	? JSON.parse(await fs.readFile(argv.flags.compare, 'utf8')) as Report
	: undefined;

const names = await discoverFixtures();
const [{ stdout: macOS }, { stdout: commit }, { stdout: status }] = await Promise.all([
	spawn('sw_vers', ['-productVersion']),
	spawn('git', ['rev-parse', '--short', 'HEAD'], { cwd: root }),
	spawn('git', ['status', '--porcelain'], { cwd: root }),
]);

const report: Report = {
	environment: {
		macOS: macOS.trim(),
		arch: process.arch,
		commit: `${commit.trim()}${status ? '-dirty' : ''}`,
	},
	fixtures: {},
};

if (names[0]) {
	await spawn(binary, [fileURLToPath(new URL(names[0], fixturesDirectory)), '--format', 'json']);
}

for (const name of names) {
	const input = fileURLToPath(new URL(name, fixturesDirectory));
	const expected = await fs.readFile(new URL(`${path.parse(name).name}.txt`, fixturesDirectory), 'utf8');
	const start = performance.now();
	const { stdout } = await spawn(binary, [input, '--format', 'json']);
	const seconds = (performance.now() - start) / 1000;
	const results = JSON.parse(stdout) as Array<{ text: string }>;
	report.fixtures[name] = {
		...score(results.map(result => result.text).join('\n'), expected),
		seconds,
	};
	report.fixtures[`PDFKit/${name}`] = score(await extractTextLayer(input), expected);
}

const rows = Object.entries(report.fixtures).map(([fixture, result]) => [
	fixture,
	result.cer.toFixed(4),
	result.wordRecall.toFixed(4),
	result.orderError.toFixed(4),
	result.seconds?.toFixed(2) ?? '-',
]);

process.stdout.write(`macOS ${report.environment.macOS}, ${report.environment.arch}, ${report.environment.commit}\n\n`);
process.stdout.write(`${table(
	[['fixture', 'cer', 'wordRecall', 'orderError', 'seconds'], ...rows],
	{ align: ['left', 'right', 'right', 'right', 'right'] },
)}\n`);

if (argv.flags.save) {
	await fs.mkdir(path.dirname(argv.flags.save), { recursive: true });
	await fs.writeFile(argv.flags.save, `${JSON.stringify(report, null, '\t')}\n`);
}

if (baseline) {
	process.stdout.write('\n');
	compareReports(report, baseline);
}
