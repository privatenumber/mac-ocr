import childProcess, { type ChildProcessByStdio } from 'node:child_process';
import { addAbortListener } from 'node:events';
import type { Readable, Writable } from 'node:stream';
import { buildArgs } from './args.ts';
import { MacOcrError, type MacOcrErrorKind } from './errors.ts';
import { binaryPath } from './process.ts';
import { normalizeInput } from './input.ts';
import type {
	Input, Inputs, OcrOptions, OcrPage, StreamPage, TextRegionsPage,
} from './types.ts';

type Page = OcrPage | TextRegionsPage;
type Collected = string | TextRegionsPage[];

type ServiceResponse = {
	result?: Page;
	error?: {
		kind: MacOcrErrorKind;
		code?: string;
		message: string;
		exitCode?: number | null;
		stderr: string;
	};
};

type QueuedRequest = {
	input: Buffer | string;
	size: number;
	options: ReturnType<typeof prepare>;
	resolve: (result: Collected) => void;
	reject: (error: unknown) => void;
	abortSubscription?: ReturnType<typeof addAbortListener>;
};

type ActiveRequest = {
	resolve: (result: Page) => void;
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
const maxQueuedRequests = 512;
const maxQueuedBytes = 64 * 1024 * 1024;
const queue: QueuedRequest[] = [];
let queuedBytes = 0;
let worker: Worker | undefined;
let draining = false;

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

const rejectAllQueued = (error: unknown): void => {
	queuedBytes = 0;
	for (const request of queue.splice(0)) {
		request.abortSubscription?.[Symbol.dispose]();
		request.reject(error);
	}
};

const settleActive = (target: Worker, response: ServiceResponse): void => {
	const { active } = target;
	if (!active) {
		return;
	}
	target.active = undefined;
	active.cleanup();
	unrefWorker(target);

	if (response?.result) {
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

const killWorker = (target: Worker, failure?: MacOcrError, rejectQueue = false): void => {
	if (target.closed) {
		return;
	}
	target.closed = true;
	target.failure = failure;
	if (worker === target) {
		worker = undefined;
		if (rejectQueue && failure) {
			rejectAllQueued(failure);
		}
	}
	target.subprocess.stdin.destroy();
	target.subprocess.stdout.destroy();
	target.subprocess.stderr.destroy();
	target.subprocess.kill('SIGKILL');
	target.subprocess.unref();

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
			true,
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

const readPage = (
	currentWorker: Worker,
	payload: string,
	signal?: AbortSignal,
): Promise<Page> => new Promise((resolve, reject) => {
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
		const result = await readPage(target, payload, signal);
		count ??= result.pageCount;
		if (!Number.isSafeInteger(count) || result.pageCount !== count || count < page
			|| result.page !== page || typeof result.text !== 'string'
			|| (request.regions && !('regions' in result && Array.isArray(result.regions)))) {
			const error = new MacOcrError(`Invalid response for page ${page}`, { kind: 'parse' });
			killWorker(target, error);
			throw error;
		}
		payload = 'next';
		yield result;
		if (request.page !== undefined || page === count) {
			return;
		}
	}
}

const collect = async ({ input, options }: QueuedRequest): Promise<Collected> => {
	worker ??= spawnWorker();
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
				target ??= spawnWorker();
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
				target.subprocess.ref();
				await target.exit;
			}
		}
	}
	return stream();
};

const drainQueue = async (): Promise<void> => {
	draining = true;
	try {
		while (queue.length > 0) {
			const request = queue.shift()!;
			queuedBytes -= request.size;
			request.abortSubscription?.[Symbol.dispose]();
			request.abortSubscription = undefined;
			try {
				request.resolve(await collect(request));
			} catch (error) {
				request.reject(error);
			}
		}
	} finally {
		draining = false;
	}
};

export const ocrWithService = async (input: Input, options?: OcrOptions): Promise<Collected> => {
	const source = normalizeInput(input);
	const size = typeof source === 'string' ? Buffer.byteLength(source) : source.byteLength;
	const signal = options?.signal;
	if (signal?.aborted) {
		throw abortError();
	}
	const exceedsCount = queue.length >= maxQueuedRequests;
	const exceedsBytes = queue.length > 0 && queuedBytes + size > maxQueuedBytes;
	if (exceedsCount || exceedsBytes) {
		throw new MacOcrError(
			`mac-ocr OCR queue capacity exceeded (${queue.length}/${maxQueuedRequests} requests, ${queuedBytes}/${maxQueuedBytes} bytes queued)`,
			{
				kind: 'runtime',
				code: 'queue_capacity_exceeded',
			},
		);
	}

	const { promise, resolve, reject } = Promise.withResolvers<Collected>();
	const request: QueuedRequest = {
		input: source,
		size,
		options: prepare(options),
		resolve,
		reject,
	};
	if (signal) {
		request.abortSubscription = addAbortListener(signal, () => {
			const index = queue.indexOf(request);
			if (index !== -1) {
				queue.splice(index, 1);
				queuedBytes -= request.size;
				request.abortSubscription?.[Symbol.dispose]();
				reject(abortError());
			}
		});
	}
	queuedBytes += size;
	queue.push(request);
	if (!draining) {
		drainQueue().catch(rejectAllQueued);
	}
	return promise;
};

export const stopService = (): void => {
	rejectAllQueued(new MacOcrError('mac-ocr service stopped', { kind: 'runtime' }));
	if (worker) {
		killWorker(worker);
	}
};

export const servicePidForTesting = (): number | undefined => (
	worker && !worker.closed && worker.pid > 0 ? worker.pid : undefined
);
