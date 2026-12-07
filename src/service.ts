import childProcess, { type ChildProcessByStdio } from 'node:child_process';
import { addAbortListener } from 'node:events';
import type { Readable, Writable } from 'node:stream';
import { buildArgs } from './args.ts';
import { MacOcrError, type MacOcrErrorKind } from './errors.ts';
import { binaryPath, toBuffer } from './process.ts';
import type { Input, OcrOptions, OcrResult } from './types.ts';

type ServiceResponse = {
	result?: OcrResult;
	error?: {
		kind: MacOcrErrorKind;
		code?: string;
		message: string;
		exitCode?: number | null;
		stderr: string;
	};
};

type QueuedRequest = {
	buffer: Buffer;
	arguments: string[];
	password?: string;
	signal?: AbortSignal;
	resolve: (result: OcrResult) => void;
	reject: (error: unknown) => void;
	abortSubscription?: ReturnType<typeof addAbortListener>;
};

type ActiveRequest = {
	resolve: (result: OcrResult) => void;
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

	if (response.result) {
		active.resolve(response.result);
		return;
	}
	if (response.error) {
		active.reject(new MacOcrError(response.error.message, {
			kind: response.error.kind,
			code: response.error.code,
			exitCode: response.error.exitCode,
			stderr: response.error.stderr,
		}));
		return;
	}
	active.reject(new MacOcrError('mac-ocr service returned an empty response', { kind: 'runtime' }));
};

const killWorker = (target: Worker, failure?: MacOcrError, rejectQueue = false): void => {
	if (target.closed) {
		return;
	}
	target.closed = true;
	if (worker === target) {
		worker = undefined;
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
	if (rejectQueue && failure) {
		rejectAllQueued(failure);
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
			kind: 'runtime',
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
			: `mac-ocr service exited with code ${code ?? 'unknown'}`;
		killWorker(nextWorker, new MacOcrError(stderr || message, {
			kind: 'runtime',
			stderr,
			exitCode: signal ? null : code,
		}));
	});

	worker = nextWorker;
	return nextWorker;
};

const executeRequest = (
	request: QueuedRequest,
): Promise<OcrResult> => new Promise((resolve, reject) => {
	if (request.signal?.aborted) {
		reject(abortError());
		return;
	}
	let payload: string;
	try {
		payload = JSON.stringify({
			arguments: request.arguments,
			input: request.buffer.toString('base64'),
			password: request.password,
		}, normalizeUnicode);
	} catch (error) {
		reject(error);
		return;
	}
	const currentWorker = worker && !worker.closed ? worker : spawnWorker();
	let abortSubscription: ReturnType<typeof addAbortListener> | undefined;

	const cleanup = (): void => {
		abortSubscription?.[Symbol.dispose]();
		abortSubscription = undefined;
	};

	if (request.signal) {
		abortSubscription = addAbortListener(request.signal, () => {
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

const drainQueue = async (): Promise<void> => {
	draining = true;
	try {
		while (queue.length > 0) {
			const request = queue.shift()!;
			queuedBytes -= request.buffer.byteLength;
			request.abortSubscription?.[Symbol.dispose]();
			request.abortSubscription = undefined;
			try {
				request.resolve(await executeRequest(request));
			} catch (error) {
				request.reject(error);
			}
		}
	} finally {
		draining = false;
	}
};

export const ocrWithService = async (input: Input, options?: OcrOptions): Promise<OcrResult> => {
	const buffer = toBuffer(input);
	const arguments_ = buildArgs(options);
	const password = options?.password || process.env.MAC_OCR_PDF_PASSWORD;
	const signal = options?.signal;
	if (signal?.aborted) {
		throw abortError();
	}
	const exceedsCount = queue.length >= maxQueuedRequests;
	const exceedsBytes = queue.length > 0 && queuedBytes + buffer.byteLength > maxQueuedBytes;
	if (exceedsCount || exceedsBytes) {
		throw new MacOcrError(
			`mac-ocr OCR queue capacity exceeded (${queue.length}/${maxQueuedRequests} requests, ${queuedBytes}/${maxQueuedBytes} bytes queued)`,
			{
				kind: 'runtime',
				code: 'queue_capacity_exceeded',
			},
		);
	}

	const { promise, resolve, reject } = Promise.withResolvers<OcrResult>();
	const request: QueuedRequest = {
		buffer,
		arguments: arguments_,
		password,
		signal,
		resolve,
		reject,
	};
	if (signal) {
		request.abortSubscription = addAbortListener(signal, () => {
			const index = queue.indexOf(request);
			if (index !== -1) {
				queue.splice(index, 1);
				queuedBytes -= request.buffer.byteLength;
				request.abortSubscription?.[Symbol.dispose]();
				reject(abortError());
			}
		});
	}
	queuedBytes += buffer.byteLength;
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
