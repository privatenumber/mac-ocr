import childProcess, { type ChildProcessByStdio } from 'node:child_process';
import { addAbortListener } from 'node:events';
import type { Readable, Writable } from 'node:stream';
import { buildArgs } from './args.ts';
import { MacOcrError, type MacOcrErrorKind } from './errors.ts';
import { binaryPath } from './process.ts';
import { inputSize, normalizeInput } from './input.ts';
import { createQueue } from './queue.ts';
import type {
	Input, Inputs, OcrOptions, OcrPage, StreamPage, TextRegionsPage,
} from './types.ts';

type Page = OcrPage | TextRegionsPage;
type Correction = 0 | 90 | 180 | 270 | null;
type ServiceResult = Page | Correction;
type Collected = string | TextRegionsPage[];

type ServiceResponse = {
	result?: ServiceResult;
	error?: {
		kind: MacOcrErrorKind;
		code?: string;
		message: string;
		exitCode?: number | null;
		stderr: string;
	};
};

type Slot = {
	worker?: Worker;
	timer?: NodeJS.Timeout;
};

type ActiveRequest = {
	resolve: (result: ServiceResult) => void;
	reject: (error: unknown) => void;
	cleanup: () => void;
};

type Worker = {
	subprocess: ChildProcessByStdio<Writable, Readable, Readable>;
	pid: number;
	stderr: string;
	stdoutBuffer: string;
	active?: ActiveRequest;
	closed: boolean;
	exit: Promise<void>;
	failure?: MacOcrError;
};

const maxStderrChars = 64 * 1024;
const slots = Array.from({ length: 4 }, (): Slot => ({}));
const queue = createQueue('ocr', slots);
const streamWorkers = new Set<Worker>();

const abortError = (): MacOcrError => new MacOcrError('mac-ocr ocr was aborted', { kind: 'abort' });

const normalizeUnicode = (_key: string, value: unknown): unknown => (
	typeof value === 'string' ? value.toWellFormed() : value
);

const unrefWorker = (target: Worker): void => {
	const { subprocess } = target;
	subprocess.unref();
	(subprocess.stdin as Writable & { unref?: () => void }).unref?.();
	(subprocess.stdout as Readable & { unref?: () => void }).unref?.();
	(subprocess.stderr as Readable & { unref?: () => void }).unref?.();
};

const settleActive = (target: Worker, response: ServiceResponse): void => {
	const { active } = target;
	if (!active) {
		return;
	}
	target.active = undefined;
	active.cleanup();
	unrefWorker(target);

	if (response?.result !== undefined) {
		active.resolve(response.result);
		return;
	}
	if (response?.error) {
		active.reject(new MacOcrError(response.error.message, {
			kind: response.error.kind,
			code: response.error.code,
			exitCode: response.error.exitCode,
			stderr: response.error.stderr,
		}));
		return;
	}
	const error = new MacOcrError('mac-ocr service returned an empty response', { kind: 'parse' });
	killWorker(target, error);
	active.reject(error);
};

const killWorker = (target: Worker, failure?: MacOcrError): void => {
	if (target.closed) {
		return;
	}
	target.closed = true;
	target.failure = failure;
	target.subprocess.ref();
	target.subprocess.stdin.destroy();
	target.subprocess.stdout.destroy();
	target.subprocess.stderr.destroy();
	target.subprocess.kill('SIGKILL');

	const { active } = target;
	target.active = undefined;
	if (active) {
		active.cleanup();
		active.reject(failure ?? new MacOcrError('mac-ocr service stopped', { kind: 'runtime' }));
	}
};

const handleStdoutLine = (target: Worker, line: string): void => {
	if (!line) {
		return;
	}
	let parsed: ServiceResponse;
	try {
		parsed = JSON.parse(line) as ServiceResponse;
	} catch (error) {
		killWorker(target, new MacOcrError(`mac-ocr service produced invalid JSON: ${error}`, {
			kind: 'parse',
			stderr: target.stderr.trim(),
			cause: error,
		}));
		return;
	}
	settleActive(target, parsed);
};

const spawnWorker = (): Worker => {
	const subprocess = childProcess.spawn(binaryPath, ['--service'], {
		stdio: ['pipe', 'pipe', 'pipe'],
	});
	const nextWorker: Worker = {
		subprocess,
		pid: subprocess.pid ?? 0,
		stderr: '',
		stdoutBuffer: '',
		closed: false,
		exit: new Promise((resolve) => {
			subprocess.once('close', () => resolve());
		}),
	};

	subprocess.stderr.setEncoding('utf8');
	subprocess.stderr.on('data', (chunk: string) => {
		const combined = nextWorker.stderr + chunk;
		nextWorker.stderr = combined.length > maxStderrChars
			? combined.slice(-maxStderrChars)
			: combined;
	});

	subprocess.stdout.setEncoding('utf8');
	subprocess.stdout.on('data', (chunk: string) => {
		nextWorker.stdoutBuffer += chunk;
		let newlineIndex = nextWorker.stdoutBuffer.indexOf('\n');
		while (newlineIndex !== -1) {
			const line = nextWorker.stdoutBuffer.slice(0, newlineIndex);
			nextWorker.stdoutBuffer = nextWorker.stdoutBuffer.slice(newlineIndex + 1);
			handleStdoutLine(nextWorker, line);
			if (nextWorker.closed) {
				return;
			}
			newlineIndex = nextWorker.stdoutBuffer.indexOf('\n');
		}
	});

	subprocess.stdin.on('error', () => {});
	subprocess.once('error', (error) => {
		const detail = error instanceof Error ? error.message : String(error);
		killWorker(
			nextWorker,
			new MacOcrError(`mac-ocr service failed to start: ${detail}`, {
				kind: 'spawn',
				stderr: nextWorker.stderr.trim(),
				cause: error,
			}),
		);
	});
	subprocess.once('close', (code, signal) => {
		const stderr = nextWorker.stderr.trim();
		const message = signal
			? `mac-ocr service was killed by ${signal}`
			: (code === 0 ? 'mac-ocr service produced no output' : `mac-ocr service exited with code ${code ?? 'unknown'}`);
		killWorker(nextWorker, new MacOcrError(stderr || message, {
			kind: code === 0 ? 'parse' : 'runtime',
			stderr,
			exitCode: signal ? null : code,
		}));
	});

	return nextWorker;
};

const readResult = (
	currentWorker: Worker,
	payload: string,
	signal?: AbortSignal,
): Promise<ServiceResult> => new Promise((resolve, reject) => {
	if (signal?.aborted) {
		reject(abortError());
		return;
	}
	if (currentWorker.closed) {
		reject(currentWorker.failure);
		return;
	}
	let abortSubscription: ReturnType<typeof addAbortListener> | undefined;

	const cleanup = (): void => {
		abortSubscription?.[Symbol.dispose]();
		abortSubscription = undefined;
	};

	if (signal) {
		abortSubscription = addAbortListener(signal, () => {
			if (currentWorker.active?.resolve !== resolve) {
				return;
			}
			killWorker(currentWorker, abortError());
		});
	}

	currentWorker.active = {
		resolve,
		reject,
		cleanup,
	};
	currentWorker.subprocess.ref();
	currentWorker.subprocess.stdin.write(`${payload}\n`);
});

const prepare = (options?: OcrOptions) => {
	const page = options?.page;
	if (page !== undefined && (!Number.isSafeInteger(page) || page < 1)) {
		throw new RangeError('page must be a positive integer');
	}
	const regions = options?.format?.type === 'textRegions';
	return {
		signal: options?.signal,
		request: {
			arguments: buildArgs(options),
			password: options?.password || process.env.MAC_OCR_PDF_PASSWORD,
			page,
			regions,
			includeWordBounds: options?.format?.type === 'textRegions' && options.format.includeWordBounds,
		},
	};
};

const invalidResult = (worker: Worker, message: string): never => {
	const error = new MacOcrError(message, { kind: 'parse' });
	killWorker(worker, error);
	throw error;
};

async function* recognize(
	target: Worker,
	input: string | Buffer,
	{ request, signal }: ReturnType<typeof prepare>,
): AsyncGenerator<Page> {
	let payload = JSON.stringify({
		...request,
		...typeof input === 'string' ? { path: input } : { input: input.toString('base64') },
	}, normalizeUnicode);
	let count: number | undefined;
	for (let page = request.page ?? 1; ; page += 1) {
		const result = await readResult(target, payload, signal);
		if (!result || typeof result !== 'object') {
			return invalidResult(target, `Invalid response for page ${page}`);
		}
		count ??= result.pageCount;
		if (!Number.isSafeInteger(count) || result.pageCount !== count || count < page
			|| result.page !== page || typeof result.text !== 'string'
			|| (request.regions && !('regions' in result && Array.isArray(result.regions)))) {
			return invalidResult(target, `Invalid response for page ${page}`);
		}
		payload = 'next';
		yield result;
		if (request.page !== undefined || page === count) {
			return;
		}
	}
}

const collect = async (
	worker: Worker,
	input: string | Buffer,
	options: ReturnType<typeof prepare>,
): Promise<Collected> => {
	const text: string[] = [];
	const pages: TextRegionsPage[] = [];
	for await (const page of recognize(worker, input, options)) {
		if ('regions' in page) {
			pages.push(page);
		} else {
			text.push(page.text);
		}
	}
	return options.request.regions ? pages : text.join('\n\n');
};

const spawnStreamWorker = () => {
	if (streamWorkers.size >= 4) {
		throw new MacOcrError('mac-ocr stream capacity exceeded', {
			kind: 'runtime',
			code: 'queue_capacity_exceeded',
		});
	}
	const worker = spawnWorker();
	streamWorkers.add(worker);
	worker.subprocess.once('close', () => streamWorkers.delete(worker));
	return worker;
};

export const streamWithService = (inputs: Inputs, options?: OcrOptions) => {
	const prepared = prepare(options);
	const { signal } = prepared;
	const documents = typeof inputs === 'string' || inputs instanceof URL || inputs instanceof Uint8Array || inputs instanceof ArrayBuffer
		? [inputs]
		: inputs;
	async function* stream(): AsyncGenerator<StreamPage> {
		let target: Worker | undefined;
		let inputIndex = 0;
		const subscription = signal && addAbortListener(signal, () => {
			if (target) {
				killWorker(target, abortError());
			}
		});
		try {
			if (signal?.aborted) {
				throw abortError();
			}
			for await (const document of documents) {
				if (signal?.aborted) {
					throw abortError();
				}
				const input = normalizeInput(document);
				target ??= spawnStreamWorker();
				for await (const page of recognize(target, input, prepared)) {
					yield {
						inputIndex,
						...page,
					};
					if (signal?.aborted) {
						throw abortError();
					}
				}
				inputIndex += 1;
			}
		} finally {
			subscription?.[Symbol.dispose]();
			if (target) {
				killWorker(target);
				await target.exit;
			}
		}
	}
	return stream();
};

const withWorker = <Result>(
	source: string | Buffer,
	signal: AbortSignal | undefined,
	run: (worker: Worker) => Promise<Result>,
) => queue.run(inputSize(source), signal, async (slot) => {
	clearTimeout(slot.timer);
	if (slot.worker?.closed) {
		await slot.worker.exit;
		if (signal?.aborted) {
			throw abortError();
		}
	}
	if (!slot.worker) {
		slot.worker = spawnWorker();
		slot.worker.subprocess.once('close', () => {
			clearTimeout(slot.timer);
			slot.worker = undefined;
			slot.timer = undefined;
		});
	}
	const { worker } = slot;
	try {
		return await run(worker);
	} finally {
		if (worker.closed) {
			// A failed launch has no PID, even before Node emits its error event.
			if (worker.failure?.kind === 'spawn' && !slots.some(({ worker: peer }) => peer && !peer.closed && peer.pid > 0)) {
				queue.rejectWaiting(worker.failure);
			}
			await worker.exit;
		} else {
			slot.timer = setTimeout(() => killWorker(worker), 30_000).unref();
		}
	}
});

export const ocrWithService = async (input: Input, options?: OcrOptions): Promise<Collected> => {
	const source = normalizeInput(input);
	const prepared = prepare(options);
	return withWorker(source, prepared.signal, worker => collect(worker, source, prepared));
};

export const orientationWithService = (
	source: Buffer,
	args: string[],
	signal?: AbortSignal,
): Promise<Correction> => (
	withWorker(source, signal, async (worker) => {
		const payload = JSON.stringify({
			detectOrientation: true,
			arguments: args,
			input: source.toString('base64'),
		}, normalizeUnicode);
		const result = await readResult(worker, payload, signal);
		if (result === null || result === 0 || result === 90 || result === 180 || result === 270) {
			return result;
		}
		return invalidResult(worker, 'Invalid orientation response');
	})
);

export const stopService = async (): Promise<void> => {
	queue.rejectWaiting(new MacOcrError('mac-ocr service stopped', { kind: 'runtime' }));
	for (const slot of slots) {
		clearTimeout(slot.timer);
		if (slot.worker) {
			killWorker(slot.worker);
		}
	}
	await Promise.all(slots.map(slot => slot.worker?.exit));
};

export const servicePidForTesting = (): number | undefined => slots.find(
	({ worker }) => worker && !worker.closed && worker.pid > 0,
)?.worker?.pid;
