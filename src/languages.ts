import { collectStdout, spawnBinary } from './process.ts';

const pending = new Map<boolean, Promise<Buffer>>();

/**
 * List the recognition languages supported on this macOS version (BCP-47
 * codes, e.g. `en-US`). These apply to both {@link ocr} and
 * {@link createSearchablePdf} — they share the same Vision recognizer. Pass
 * `{ fast: true }` for the set available to the fast recognizer.
 */
export const supportedLanguages = async (options?: { fast?: boolean }): Promise<string[]> => {
	const fast = Boolean(options?.fast);
	let query = pending.get(fast);
	if (!query) {
		const args = fast ? ['languages', '--fast'] : ['languages'];
		query = collectStdout(spawnBinary(args), 'mac-ocr languages').finally(() => {
			pending.delete(fast);
		});
		pending.set(fast, query);
	}
	const stdout = await query;
	return stdout.toString('utf8').trim().split('\n').filter(Boolean);
};
