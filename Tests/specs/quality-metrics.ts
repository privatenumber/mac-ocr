import { describe, test, expect } from 'manten';
import { characterErrorRate, wordRecall, orderError } from '../quality/metrics.ts';

describe('quality metrics', () => {
	test('ignores whitespace and line breaks', () => {
		const predicted = 'The garden\n grows.  Birds sing.';
		const expected = 'The garden grows.\n\nBirds sing.';
		expect(characterErrorRate(predicted, expected)).toBe(0);
		expect(wordRecall(predicted, expected)).toBe(1);
		expect(orderError(predicted, expected)).toBe(0);
	});

	test('distinguishes swapped sentences from character errors', () => {
		const expected = 'The garden grows. Birds sing.';
		const predicted = 'Birds sing. The garden grows.';
		expect(wordRecall(predicted, expected)).toBe(1);
		expect(orderError(predicted, expected)).toBeGreaterThan(0);
		expect(orderError(predicted, expected)).toBeLessThan(1);
	});

	test('counts fully reversed unique words', () => {
		expect(orderError('a b c d', 'd c b a')).toBe(1);
	});

	test('counts one substitution in ten characters', () => {
		expect(characterErrorRate('abcxefghij', 'abcdefghij')).toBe(0.1);
	});

	test('rejects empty expected text', () => {
		expect(() => characterErrorRate('text', '')).toThrow('Expected text is empty');
		expect(() => wordRecall('text', '')).toThrow('Expected text is empty');
	});

	test('segments Japanese text without spaces', () => {
		const expected = '確定申告書の提出に当たり源泉徴収票は不要です';
		const predicted = '確定申告書の提出に当たり不要です';
		expect(wordRecall(predicted, expected)).toBeGreaterThan(0.5);
		expect(wordRecall(predicted, expected)).toBeLessThan(1);
		expect(orderError(predicted, expected)).toBe(0);
	});
});
