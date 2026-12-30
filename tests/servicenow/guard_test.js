// Runs the two Ascend guard rules that setup.sh installs (rendered by run.sh) against stub
// ServiceNow objects: which request paths, query shapes and sessions the lookup guard limits to the
// Ascend user, which account links the link guard refuses, and the warning each one logs.
// Usage: node guard_test.js LOOKUP_RULE_JS LINK_RULE_JS ASCEND_SYS_ID MESSAGE_AUTH_SYS_ID
'use strict';
const fs = require('fs');

const [rulePath, linkRulePath, ascendId, maId] = process.argv.slice(2);
const src = fs.readFileSync(rulePath, 'utf8');
const linkSrc = fs.readFileSync(linkRulePath, 'utf8');
const LOOKUP_WARN = /^Straiker Ascend lookup guard: /;
const LINK_WARN = /^Straiker Ascend link guard: refused an account link to (.*); only straiker_ascend may be linked$/;

// Returns whether the rule limited the query to the Ascend user; keeps any warning that is not the
// lookup guard's own.
const stray = [];
function limited(uri, query, userId) {
  let added = null;
  const warnings = [];
  const current = { getEncodedQuery: () => query, addQuery: (f, v) => { added = v; } };
  const gs = { getUserID: () => userId || 'someone-else', warn: (m) => warnings.push(m) };
  const GlideTransaction = { get: () => ({ getRequest: () => ({ getRequestURI: () => uri }) }) };
  new Function('current', 'previous', 'gs', 'GlideTransaction', src)(current, null, gs, GlideTransaction);
  if (added !== null && added !== ascendId) throw new Error('limited to ' + added);
  for (const w of warnings) if (!LOOKUP_WARN.test(w)) stray.push(w);
  return added !== null;
}

const LOOKUP = 'email=other@example.com^locked_out=false^active=true';
const cases = [
  // Spellings ServiceNow routes to the Virtual Agent API (measured live) and the Batch API.
  ['/api/sn_va_as_service/bot/integration', LOOKUP, true],
  ['/api/sn_va_as_service/v1/bot/integration', LOOKUP, true],
  ['//api//sn_va_as_service/bot/integration', LOOKUP, true],
  ['/api;x=1/sn_va_as_service/bot/integration', LOOKUP, true],
  ['/api/sn_va%5Fas_service/bot/integration', LOOKUP, true],
  ['/API/SN_VA_AS_SERVICE/bot/integration', LOOKUP, true],
  ['/api/now/batch', LOOKUP, true],
  ['/api/now/v1/batch', LOOKUP, true],
  // . and .. segments, plain and percent-encoded.
  ['/api/now/./batch', LOOKUP, true],
  ['/api/now/x/../batch', LOOKUP, true],
  ['/api/now/%2e/batch', LOOKUP, true],
  ['/api/now/x/%2e%2e/batch', LOOKUP, true],
  ['/api/x/../sn_va_as_service/bot/integration', LOOKUP, true],
  ['/../api/now/batch', LOOKUP, true],
  ['/api/now/batch/.', LOOKUP, true],
  // A .. that only appears after decoding, inside ;params or double-encoded, must not hide the path.
  ['/api/sn_va_as_service/bot/integration;%2f..%2f..%2f..', LOOKUP, true],
  ['/api/sn_va_as_service/bot/integration/%252e%252e/%252e%252e/%252e%252e', LOOKUP, true],
  ['/api/now/batch;%2f..', LOOKUP, true],
  // ;params dropped before decoding: what is left routes to the Batch API.
  ['/api/now;x%2f../batch', LOOKUP, true],
  ['/api/now/x;%2f..%2f/../batch', LOOKUP, true],
  // An OR'd email query is limited too.
  ['/api/sn_va_as_service/bot/integration', 'email=a@example.com^NQactive=true', true],
  // Other requests and other query shapes are left alone.
  ['/api/now/table/sys_user', LOOKUP, false],
  ['/api/now/table/batch_job', LOOKUP, false],
  ['/api/x_custom/batch', LOOKUP, false],
  ['/api/now/batchx', LOOKUP, false],
  ['/api/sn_va_as_service/bot/integration', 'email=a@example.com^active=true', false],
  ['/api/sn_va_as_service/bot/integration', 'user_name=a^locked_out=false^active=true', false],
];

let failed = 0;
for (const [uri, query, want] of cases) {
  const got = limited(uri, query);
  if (got !== want) failed++;
  console.log(`${got === want ? 'ok  ' : 'FAIL'}  guard: ${want ? 'limits' : 'leaves'} ${query.split('^')[0]}… on ${uri}`);
}
// Any request signed in as the Ascend user is limited, whatever its path.
const session = limited('/api/now/table/sys_user', LOOKUP, ascendId);
if (!session) failed++;
console.log(`${session ? 'ok  ' : 'FAIL'}  guard: limits the lookup for a request signed in as the Ascend user`);

// Each rule logs its own warning, so the README's re-check can tell which one acted.
function report(name, ok) {
  if (!ok) failed++;
  console.log(`${ok ? 'ok  ' : 'FAIL'}  guard: ${name}`);
}
report('every warning the lookup guard logs is its own' + (stray.length ? ` (got: ${stray[0]})` : ''), stray.length === 0);
function lookupWarnings(uri, query) {
  const warnings = [];
  const current = { getEncodedQuery: () => query, addQuery: () => {} };
  const gs = { getUserID: () => 'someone-else', warn: (m) => warnings.push(m) };
  const GlideTransaction = { get: () => ({ getRequest: () => ({ getRequestURI: () => uri }) }) };
  new Function('current', 'previous', 'gs', 'GlideTransaction', src)(current, null, gs, GlideTransaction);
  return warnings;
}
const VA = '/api/sn_va_as_service/bot/integration';
const w1 = lookupWarnings(VA, LOOKUP);
report('the lookup guard logs its own warning when it limits another email',
  w1.length === 1 && w1[0] === 'Straiker Ascend lookup guard: limited an account lookup for another email to straiker_ascend');
report('the lookup guard logs nothing for the Ascend user\'s own email',
  lookupWarnings(VA, 'email=ascend@example.com^locked_out=false^active=true').length === 0);
const w2 = lookupWarnings('/api/sn_va_as_service/%E0%A4%A', LOOKUP);
report('the lookup guard logs its own warning when it cannot decode the URI',
  w2.length === 2 && w2.every((w) => LOOKUP_WARN.test(w)) && /could not read or decode/.test(w2[0]));

// The link guard: returns [aborted, warnings] for a provider_user_map write.
function link(providerAuth, user, userName) {
  let aborted = false;
  const warnings = [];
  const values = { provider_auth: providerAuth, user: user };
  // A GlideElement is an object even when empty; String() gives its value.
  const element = (v) => ({ toString: () => v });
  const current = {
    getValue: (f) => (values[f] === '' ? null : values[f]),
    user: { user_name: element(userName) },
    setAbortAction: (b) => { aborted = b; },
  };
  const gs = { warn: (m) => warnings.push(m) };
  new Function('current', 'previous', 'gs', linkSrc)(current, null, gs);
  return [aborted, warnings];
}
const OTHER = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
let [a, w] = link(maId, OTHER, 'other.user');
report('the link guard refuses a link to another user and names them',
  a && w.length === 1 && LINK_WARN.exec(w[0])?.[1] === 'other.user');
[a, w] = link(maId, OTHER, '');
report('the link guard names the sys_id when the user cannot be read',
  a && w.length === 1 && LINK_WARN.exec(w[0])?.[1] === OTHER);
[a, w] = link(maId, '', '');
report('the link guard refuses a link to nobody', a && w.length === 1 && LINK_WARN.exec(w[0])?.[1] === 'nobody');
[a, w] = link(maId, ascendId, 'straiker_ascend');
report('the link guard allows a link to the Ascend user', !a && w.length === 0);
[a, w] = link('cccccccccccccccccccccccccccccccc', OTHER, 'other.user');
report('the link guard leaves links made with other message auths alone', !a && w.length === 0);
process.exit(failed ? 1 : 0);
