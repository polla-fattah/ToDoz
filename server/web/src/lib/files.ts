/** Files on comments, kept and named the way the apps do it, so either can open what the other attached. */
import type { Attachment } from '../types';

export const MAX_FILE_BYTES = 100 * 1024 * 1024;

const MIME: Record<string, string> = {
  jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', gif: 'image/gif', webp: 'image/webp', heic: 'image/heic', bmp: 'image/bmp',
  pdf: 'application/pdf', txt: 'text/plain', md: 'text/markdown', csv: 'text/csv', json: 'application/json', zip: 'application/zip',
  mp3: 'audio/mpeg', m4a: 'audio/mp4', aac: 'audio/aac', wav: 'audio/wav', ogg: 'audio/ogg', opus: 'audio/opus',
  mp4: 'video/mp4', mov: 'video/quicktime', mkv: 'video/x-matroska', webm: 'video/webm', ics: 'text/calendar',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
};

/** What kind of file it is: as the browser says, without extras such as "; codecs=opus", else by its ending. */
export function mimeOf(file: { name: string; type: string }): string {
  const said = file.type.split(';')[0].trim();
  return said || (MIME[file.name.split('.').pop()?.toLowerCase() ?? ''] ?? 'application/octet-stream');
}

/** Shown as a picture. Not SVG, which can hold more than a picture, nor HEIC, which browsers do not draw. */
export const isImage = (a: Pick<Attachment, 'mime_type'>) => /^image\/(jpeg|png|gif|webp|bmp|avif)$/.test(a.mime_type);
export const isAudio = (a: Pick<Attachment, 'mime_type'>) => a.mime_type.startsWith('audio/');

/** The kinds of recording a browser may make, best first: what every ToDoz app can play comes before the rest. */
export const RECORDINGS: [type: string, ending: string][] = [
  ['audio/mp4;codecs=mp4a.40.2', 'm4a'],
  ['audio/webm;codecs=opus', 'webm'],
  ['audio/ogg;codecs=opus', 'ogg'],
  ['audio/mp4', 'm4a'],
];

export function voiceNoteName(at: Date, ending: string): string {
  const p = (n: number) => String(n).padStart(2, '0');
  return `Voice note ${at.getFullYear()}-${p(at.getMonth() + 1)}-${p(at.getDate())} ${p(at.getHours())}-${p(at.getMinutes())}.${ending}`;
}

export const recordingTime = (seconds: number) => `${String(Math.floor(seconds / 60)).padStart(2, '0')}:${String(seconds % 60).padStart(2, '0')}`;

/** The SHA-256 of a file in hex: the name the server keeps it under. */
export async function hashOf(data: ArrayBuffer): Promise<string> {
  if (!crypto.subtle) throw new Error('Files need a secure (https) address.');
  return [...new Uint8Array(await crypto.subtle.digest('SHA-256', data))].map((b) => b.toString(16).padStart(2, '0')).join('');
}
