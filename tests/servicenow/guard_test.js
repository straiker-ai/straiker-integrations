// Runs the Ascend lookup guard rule that setup.sh installs (rendered by run.sh) against stub
// ServiceNow objects: which request paths, query shapes and sessions it limits to the Ascend user.
// Usage: node guard_test.js RULE_JS ASCEND_SYS_ID
'use strict';
const fs = require('fs');

const [rulePath, ascendId] = process.argv.slice(2);
const src = fs.readFileSync(rulePath, 'utf8');

// Returns whether the rule limited the query to the Ascend user.
function limited(uri, query, userId) {
  let added = null;
  const current = { getEncodedQuery: () => query, addQuery: (f, v) => { added = v; } };
  const gs = { getUserID: () => userId || 'someone-else', warn: () => {} };
  const GlideTransaction = { get: () => ({ getRequest: () => ({ getRequestURI: () => uri }) }) };
  new Function('current', 'previous', 'gs', 'GlideTransaction', src)(current, null, gs, GlideTransaction);
  if (added !== null && added !== ascendId) throw new Error('limited to ' + added);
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
process.exit(failed ? 1 : 0);
