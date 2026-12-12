import { addAbortListener } from 'node:events';
import { MacOcrError } from './errors.ts';

const maxWaiting = 1024;
const maxBytes = 64 * 1024 * 1024;

type Waiter<Slot> = {
	size: number;
	resolve: (slot: Slot) => void;
	reject: (error: unknown) => void;
	subscription?: ReturnType<typeof addAbortListener>;
};

export const createQueue = <Slot extends object>(label: string, slots: Slot[]) => {
	const available = slots.slice();
	const waiting = new Set<Waiter<Slot>>();
	let bytes = 0;

	const remove = (waiter: Waiter<Slot>) => {
		waiting.delete(waiter);
		bytes -= waiter.size;
		waiter.subscription?.[Symbol.dispose]();
	};

	const wait = (size: number, signal?: AbortSignal) => {
		if (waiting.size >= maxWaiting || bytes + size > maxBytes) {
			throw new MacOcrError(`mac-ocr ${label} queue capacity exceeded (${waiting.size}/${maxWaiting} requests, ${bytes}/${maxBytes} bytes queued)`, {
				kind: 'runtime',
				code: 'queue_capacity_exceeded',
			});
		}
		const { promise, resolve, reject } = Promise.withResolvers<Slot>();
		const waiter: Waiter<Slot> = {
			size,
			resolve,
			reject,
		};
		waiting.add(waiter);
		bytes += size;
		if (signal) {
			waiter.subscription = addAbortListener(signal, () => {
				remove(waiter);
				reject(new MacOcrError(`mac-ocr ${label} was aborted`, { kind: 'abort' }));
			});
		}
		return promise;
	};

	const run = async <Result>(
		size: number,
		signal: AbortSignal | undefined,
		task: (slot: Slot) => Promise<Result>,
	) => {
		if (signal?.aborted) {
			throw new MacOcrError(`mac-ocr ${label} was aborted`, { kind: 'abort' });
		}
		const slot = available.pop() ?? await wait(size, signal);
		try {
			if (signal?.aborted) {
				throw new MacOcrError(`mac-ocr ${label} was aborted`, { kind: 'abort' });
			}
			return await task(slot);
		} finally {
			const next = waiting.values().next().value;
			if (next) {
				remove(next);
				next.resolve(slot);
			} else {
				available.push(slot);
			}
		}
	};

	const rejectWaiting = (error: unknown) => {
		for (const waiter of waiting) {
			remove(waiter);
			waiter.reject(error);
		}
	};
	return {
		run,
		rejectWaiting,
	};
};
