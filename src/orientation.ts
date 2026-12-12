import { buildArgs } from './args.ts';
import { toBuffer } from './process.ts';
import { orientationWithService } from './service.ts';

/** Clockwise quarter-turn correction after EXIF orientation, or null for no text or a tie. */
export const detectOrientation = async (
	input: Uint8Array,
	{ languages, signal }: {
		languages?: string[];
		signal?: AbortSignal;
	} = {},
): Promise<0 | 90 | 180 | 270 | null> => {
	if (!(input instanceof Uint8Array)) {
		throw new TypeError('Expected a Uint8Array of image bytes.');
	}
	return orientationWithService(toBuffer(input), buildArgs({ languages }), signal);
};
