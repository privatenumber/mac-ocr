export const normalizeText = (text: string): string => text.normalize('NFC').replaceAll(/\s+/g, ' ').trim();

const editDistance = (a: string[], b: string[]): number => {
	let previous = Uint32Array.from({ length: b.length + 1 }, (_, index) => index);
	let current = new Uint32Array(b.length + 1);
	for (let i = 1; i <= a.length; i += 1) {
		current[0] = i;
		for (let j = 1; j <= b.length; j += 1) {
			const cost = a[i - 1] === b[j - 1] ? 0 : 1;
			current[j] = Math.min(previous[j]! + 1, current[j - 1]! + 1, previous[j - 1]! + cost);
		}
		[previous, current] = [current, previous];
	}
	return previous[b.length]!;
};

/** Code-point edit distance divided by the expected length. Order-sensitive; can exceed 1. */
export const characterErrorRate = (predicted: string, expected: string): number => {
	const expectedPoints = [...normalizeText(expected)];
	if (expectedPoints.length === 0) {
		throw new Error('Expected text is empty');
	}
	return editDistance([...normalizeText(predicted)], expectedPoints) / expectedPoints.length;
};

const wordSegmenter = new Intl.Segmenter(undefined, { granularity: 'word' });

const words = (text: string): string[] => {
	const normalized = normalizeText(text);
	if (normalized === '') {
		return [];
	}
	const result: string[] = [];
	for (const { segment, isWordLike } of wordSegmenter.segment(normalized)) {
		if (isWordLike) {
			result.push(segment);
		}
	}
	return result;
};

const countWords = (list: string[]): Map<string, number> => {
	const counts = new Map<string, number>();
	for (const word of list) {
		counts.set(word, (counts.get(word) ?? 0) + 1);
	}
	return counts;
};

/** Fraction of expected words present in the output, ignoring order (multiset match). */
export const wordRecall = (predicted: string, expected: string): number => {
	const expectedWords = words(expected);
	if (expectedWords.length === 0) {
		throw new Error('Expected text is empty');
	}
	const available = countWords(words(predicted));
	let matched = 0;
	for (const word of expectedWords) {
		const count = available.get(word) ?? 0;
		if (count > 0) {
			matched += 1;
			available.set(word, count - 1);
		}
	}
	return matched / expectedWords.length;
};

/**
 * Normalized Kendall tau distance over words that occur exactly once in both texts:
 * 0 = same order, 1 = fully reversed. Misrecognized words are excluded,
 * so this measures order only.
 */
export const orderError = (predicted: string, expected: string): number => {
	const predictedWords = words(predicted);
	const expectedWords = words(expected);
	const predictedCounts = countWords(predictedWords);
	const expectedCounts = countWords(expectedWords);
	const predictedIndex = new Map(predictedWords.map((word, index) => [word, index]));
	const sequence = expectedWords
		.filter(word => expectedCounts.get(word) === 1 && predictedCounts.get(word) === 1)
		.map(word => predictedIndex.get(word)!);
	if (sequence.length < 2) {
		return 0;
	}
	let inversions = 0;
	for (let i = 0; i < sequence.length; i += 1) {
		for (let j = i + 1; j < sequence.length; j += 1) {
			if (sequence[i]! > sequence[j]!) {
				inversions += 1;
			}
		}
	}
	return inversions / ((sequence.length * (sequence.length - 1)) / 2);
};
