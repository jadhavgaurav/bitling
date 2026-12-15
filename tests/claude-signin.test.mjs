import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
const run = promisify(execFile);

test('a signed-out Claude Code entry is told apart from a token that only needs renewing', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-signin-'));
  try {
    const probe = join(directory, 'main.swift');
    await writeFile(probe, `
import Foundation
let now = Date()
let ms = now.timeIntervalSince1970 * 1000
func entry(_ access: String, _ refresh: String, expiresAt: Double?, refreshExpiresAt: Double?) -> Data {
    var oauth: [String: Any] = ["accessToken": access, "refreshToken": refresh]
    if let expiresAt { oauth["expiresAt"] = expiresAt }
    if let refreshExpiresAt { oauth["refreshTokenExpiresAt"] = refreshExpiresAt }
    return try! JSONSerialization.data(withJSONObject: ["claudeAiOauth": oauth])
}
let cases: [(String, Data?)] = [
    ("live", entry("a", "r", expiresAt: ms + 3_600_000, refreshExpiresAt: ms + 86_400_000)),
    ("expired", entry("a", "r", expiresAt: ms - 1000, refreshExpiresAt: ms + 86_400_000)),
    ("emptied", entry("", "", expiresAt: nil, refreshExpiresAt: ms - 1000)),
    ("refreshLapsed", entry("a", "r", expiresAt: ms - 1000, refreshExpiresAt: ms - 1000)),
    ("noEntry", try! JSONSerialization.data(withJSONObject: ["mcpOAuth": [:] as [String: Any]])),
    ("unreadable", nil),
]
for (name, data) in cases {
    switch ClaudeSignIn.parse(data, now: now) {
    case .token: print(name, "token")
    case .expired: print(name, "expired")
    case .signedOut: print(name, "signedOut")
    case .unreadable: print(name, "unreadable")
    }
}
`);
    const binary = join(directory, 'probe');
    await run('swiftc', ['-swift-version', '5', 'apps/macos/Sources/QuotaWatcher.swift', probe, '-o', binary]);
    const out = Object.fromEntries((await run(binary)).stdout.trim().split('\n').map(line => line.split(' ')));
    assert.deepEqual(out, {
      live: 'token',
      expired: 'expired',
      emptied: 'signedOut',
      refreshLapsed: 'signedOut',
      noEntry: 'signedOut',
      unreadable: 'unreadable',
    });
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
