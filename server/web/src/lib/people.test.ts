import { describe, expect, it } from 'vitest';
import { activeDevices, CODE_LIFETIMES, deleteConfirmed, formatBytes, lastActive, lastSeenText, type PersonDevice } from './people';

const device = (over: Partial<PersonDevice> = {}): PersonDevice => ({ id: 'd', name: 'Phone', createdAt: 0, lastSeen: null, revoked: false, ...over });

describe('people helpers', () => {
  it('writes sizes the way people read them', () => {
    expect(formatBytes(0)).toBe('0 B');
    expect(formatBytes(1023)).toBe('1023 B');
    expect(formatBytes(1536)).toBe('1.5 KB');
    expect(formatBytes(5 * 1024 * 1024)).toBe('5.0 MB');
    expect(formatBytes(250 * 1024 * 1024)).toBe('250 MB');
    expect(formatBytes(3 * 1024 ** 3)).toBe('3.0 GB');
  });

  it('says when somebody was last seen', () => {
    const now = 1_000_000;
    expect(lastSeenText(null, now)).toBe('never');
    expect(lastSeenText(now - 10, now)).toBe('just now');
    expect(lastSeenText(now + 500, now)).toBe('just now'); // a clock a little ahead
    expect(lastSeenText(now - 60, now)).toBe('1 minute ago');
    expect(lastSeenText(now - 5 * 3600, now)).toBe('5 hours ago');
    expect(lastSeenText(now - 3 * 86400, now)).toBe('3 days ago');
    expect(lastSeenText(now - 90 * 86400, now)).toBe('3 months ago');
  });

  it('finds the latest sign of life, ignoring signed-out devices', () => {
    expect(lastActive({ devices: [], lastUsedToken: null })).toBeNull();
    expect(lastActive({ devices: [device({ lastSeen: 100 }), device({ lastSeen: 300, revoked: true })], lastUsedToken: null })).toBe(100);
    expect(lastActive({ devices: [device({ lastSeen: 100 })], lastUsedToken: 200 })).toBe(200);
  });

  it('counts only devices that are still signed in', () => {
    expect(activeDevices({ devices: [device(), device({ revoked: true })] })).toHaveLength(1);
  });

  it('needs the exact name before a person can be deleted', () => {
    expect(deleteConfirmed('Bob', 'Bob')).toBe(true);
    expect(deleteConfirmed('  Bob ', 'Bob')).toBe(true);
    expect(deleteConfirmed('bob', 'Bob')).toBe(false);
    expect(deleteConfirmed('', 'Bob')).toBe(false);
  });

  it('offers exactly the code lifetimes the server accepts', () => {
    expect(CODE_LIFETIMES.map((c) => c.minutes)).toEqual([10, 60, 1440, 10080]);
  });
});
