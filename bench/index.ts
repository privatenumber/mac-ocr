import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { cli } from 'cleye';
import { table } from 'md-pen';
import { ocr } from '../src/index.ts';
import {
	measureBurstOcr,
	measureCliMultiprocess,
	measurePagesStream,
	measureSearchablePdf,
	measureSequentialOcr,
} from './scenarios.ts';
import {
	binaryPath,
	fileSha256,
	gitCommit,
	readFixture,
	round1,
	type BenchmarkReport,
	type ScenarioResult,
} from './utils.ts';

const formatReport = (report: BenchmarkReport, baseline?: BenchmarkReport): string => {
	const header = `mac-ocr benchmark (${report.gitCommit}, Node ${report.host.nodeVersion}, ${report.host.arch}, ${report.host.cpuCount} CPUs)`;

	if (baseline) {
		const baselineByName = new Map(baseline.scenarios.map(scenario => [scenario.name, scenario]));
		const rows = report.scenarios.map((scenario) => {
			const previous = baselineByName.get(scenario.name);
			if (!previous) {
				return [scenario.name, '-', scenario.totalMs, 'new', '-', scenario.perOpMs];
			}
			const deltaPercent = ((scenario.totalMs - previous.totalMs) / previous.totalMs) * 100;
			const sign = deltaPercent > 0 ? '+' : '';
			return [
				scenario.name,
				previous.totalMs,
				scenario.totalMs,
				`${sign}${round1(deltaPercent)}%`,
				previous.perOpMs,
				scenario.perOpMs,
			];
		});
		return [
			header,
			`Comparing against baseline ${baseline.gitCommit} (${baseline.timestamp}):`,
			table(
				[['Scenario', 'Base (ms)', 'Current (ms)', 'Delta', 'Base / op', 'Current / op'], ...rows],
				{ align: ['left', 'right', 'right', 'right', 'right', 'right'] },
			),
		].join('\n\n');
	}

	const rows = report.scenarios.map((scenario) => {
		const percentiles = scenario.medianOpMs === undefined || scenario.p95OpMs === undefined
			? '-'
			: `${scenario.medianOpMs} / ${scenario.p95OpMs}`;
		return [
			scenario.name,
			scenario.operations,
			scenario.totalMs,
			scenario.perOpMs,
			percentiles,
			scenario.nodeRssMb ?? '-',
			scenario.outputBytes ?? '-',
		];
	});
	return [
		header,
		table(
			[['Scenario', 'Ops', 'Total (ms)', 'Per op (ms)', 'Median / p95 (ms)', 'Node RSS (MB)', 'Output (B)'], ...rows],
			{ align: ['left', 'right', 'right', 'right', 'right', 'right', 'right'] },
		),
	].join('\n\n');
};

const argv = cli({
	name: 'bench',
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
		description: 'Run mac-ocr performance benchmarks',
	},
});

// Read baseline before saving so `--save` and `--compare` can target the same path safely.
const baseline = argv.flags.compare
	? JSON.parse(await fs.readFile(argv.flags.compare, 'utf8')) as BenchmarkReport
	: undefined;

const [hello, empty, documentPhoto, scannedPdf, multipagePdf, binarySha256] = await Promise.all([
	readFixture('hello.png'),
	readFixture('empty.png'),
	readFixture('document-photo.png'),
	readFixture('scanned-200dpi.pdf'),
	readFixture('multipage.pdf'),
	fileSha256(binaryPath),
]);

// Warm macOS Vision model caches and the main-thread Node OCR path before timing.
// Subprocess scenarios (ocr.pages, searchable-pdf, CLI) still include process startup.
const warmup = await ocr(hello);
if (!warmup.text.includes('Hello World')) {
	throw new Error(`Warmup OCR failed: ${JSON.stringify(warmup.text)}`);
}

const scenarios: ScenarioResult[] = [
	await measureSequentialOcr(documentPhoto, 20),
	await measureBurstOcr({
		documentPhoto,
		hello,
		empty,
	}, 50),
	await measurePagesStream(multipagePdf, 10),
	...await measureSearchablePdf({
		documentPhoto,
		scannedPdf,
		multipagePdf,
	}),
	await measureCliMultiprocess(4),
	await measureCliMultiprocess(8),
	await measureCliMultiprocess(16),
];

const report: BenchmarkReport = {
	timestamp: new Date().toISOString(),
	gitCommit: await gitCommit(),
	binarySha256,
	host: {
		platform: process.platform,
		arch: process.arch,
		cpuCount: os.cpus().length,
		nodeVersion: process.version,
	},
	scenarios,
};

if (argv.flags.save) {
	await fs.mkdir(path.dirname(argv.flags.save), { recursive: true });
	await fs.writeFile(argv.flags.save, `${JSON.stringify(report, null, '\t')}\n`, 'utf8');
}

process.stdout.write(`${formatReport(report, baseline)}\n`);
