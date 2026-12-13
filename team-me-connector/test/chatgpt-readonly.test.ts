import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js';
import { hashPassphrase } from '../src/auth/crypto.js';
import { CLAUDE_CALLBACK, PASSPHRASE, authorizeUrl, login, pkce, register, requestIdFrom, signIn, start, token } from './helpers.js';

const callback = 'https://chatgpt.com/connector/oauth/private-test-123';
const secondCallback = 'https://chatgpt.com/connector/oauth/private-test-456';
const readonly = 'team-me:read';
const writes = ['create_assignment', 'request_approval', 'submit_deliverable', 'update_assignment_status'];

describe('optional ChatGPT connection', () => {
  it('does not accept the ChatGPT callback by default', async () => {
    const s = await start();
    try {
      assert.equal((await register(s.base, { redirect_uris: [callback] })).status, 400);
    } finally {
      await s.close();
    }
  });

  it('keeps the optional ChatGPT passphrase separate from the owner passphrase', async () => {
    const separate = 'test-only passphrase for the ChatGPT connection';
    const s = await start({
      CHATGPT_READ_ONLY_REDIRECT_URIS: callback,
      CHATGPT_READ_ONLY_PASSPHRASE_HASH: await hashPassphrase(separate),
    });
    try {
      const { client_id: dotId } = await (await register(s.base, { redirect_uris: [callback] })).json() as { client_id: string };
      const dotPage = await (await fetch(authorizeUrl(s.base, dotId, pkce().challenge, { redirect_uri: callback }))).text();
      const dotRequest = requestIdFrom(dotPage);
      assert.equal((await login(s.base, dotRequest, PASSPHRASE)).status, 401);
      assert.equal((await login(s.base, dotRequest, separate)).status, 302);
      const { client_id: claudeId } = await (await register(s.base)).json() as { client_id: string };
      const claudePage = await (await fetch(authorizeUrl(s.base, claudeId, pkce().challenge))).text();
      const claudeRequest = requestIdFrom(claudePage);
      assert.equal((await login(s.base, claudeRequest, separate)).status, 401);
      assert.equal((await login(s.base, claudeRequest, PASSPHRASE)).status, 302);
    } finally {
      await s.close();
    }
  });

  it('requires an exact dedicated callback and enforces the read-only grant through refresh and MCP', async () => {
    const s = await start({ CHATGPT_READ_ONLY_REDIRECT_URIS: [callback, secondCallback].join(',') });
    const client = new Client({ name: 'private-test', version: '0.0.1' });
    const claude = new Client({ name: 'claude-test', version: '0.0.1' });
    try {
      assert.equal((await register(s.base, { redirect_uris: [callback + '-other'] })).status, 400);
      assert.equal((await register(s.base, { redirect_uris: [callback, CLAUDE_CALLBACK] })).status, 400);
      assert.equal((await register(s.base, { redirect_uris: [callback, secondCallback] })).status, 400);
      const otherRegistration = await register(s.base, { redirect_uris: [secondCallback] });
      assert.ok(otherRegistration.ok, await otherRegistration.clone().text());
      const other = await otherRegistration.json() as { client_id: string };
      const otherPage = await fetch(authorizeUrl(s.base, other.client_id, pkce().challenge, { redirect_uri: secondCallback, scope: 'team-me' }));
      assert.equal(otherPage.status, 200);
      assert.match(await otherPage.text(), /can only read/);
      const res = await register(s.base, { client_name: 'Team Me Private Test', redirect_uris: [callback] });
      assert.ok(res.ok, await res.clone().text());
      const { client_id } = await res.json() as { client_id: string };
      const { challenge, verifier } = pkce();
      const page = await fetch(authorizeUrl(s.base, client_id, challenge, { redirect_uri: callback, scope: 'team-me' }));
      assert.equal(page.status, 200);
      const markup = await page.text();
      assert.match(markup, /can only read/);
      const consent = await login(s.base, requestIdFrom(markup), PASSPHRASE);
      assert.equal(consent.status, 302);
      const code = new URL(consent.headers.get('location')!).searchParams.get('code')!;
      const exchange = await token(s.base, {
        grant_type: 'authorization_code', client_id, code, code_verifier: verifier, redirect_uri: callback, resource: s.base + '/mcp',
      });
      assert.ok(exchange.ok, await exchange.clone().text());
      const original = await exchange.json() as { scope: string; refresh_token: string };
      assert.equal(original.scope, readonly);
      const update = await token(s.base, {
        grant_type: 'refresh_token', client_id, refresh_token: original.refresh_token, resource: s.base + '/mcp',
      });
      assert.ok(update.ok, await update.clone().text());
      const refreshed = await update.json() as { scope: string; access_token: string };
      assert.equal(refreshed.scope, readonly);
      const connect = (instance: Client, accessToken: string) => instance.connect(new StreamableHTTPClientTransport(new URL(s.base + '/mcp'), {
        requestInit: { headers: { Authorization: 'Bearer ' + accessToken } },
      }));
      await connect(client, refreshed.access_token);
      assert.deepEqual((await client.listTools()).tools.map((tool) => tool.name).sort(), [
        'get_assignment', 'get_deliverable', 'list_approvals', 'list_assignments', 'list_deliverables', 'list_workspaces',
      ]);
      const read = await client.callTool({ name: 'list_workspaces', arguments: {} });
      assert.notEqual(read.isError, true);
      for (const name of writes) {
        const rejected = await client.callTool({ name, arguments: {} }).then((result) => result.isError === true, () => true);
        assert.equal(rejected, true, name);
      }
      await connect(claude, (await signIn(s.base)).access_token);
      const legacyTools = (await claude.listTools()).tools.map((tool) => tool.name);
      for (const name of writes) assert.ok(legacyTools.includes(name), name);
    } finally {
      await client.close();
      await claude.close();
      await s.close();
    }
  });
});
