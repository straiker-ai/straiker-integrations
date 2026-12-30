// Runs platforms/servicenow/guardrail's transformers as ServiceNow's script engine would, with a
// stub gs. Usage: node guardrail_test.js GUARDRAIL_DIR
// The verdicts are Straiker's /api/v3/detect answers, reduced to the fields the script reads.
const fs = require("fs");
const path = require("path");
const vm = require("vm");
const dir = process.argv[2];
const src = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const REQUEST = src("request_transformer.js");
const RESPONSE = src("response_transformer.js");
let fails = 0;
function run(script, inputs) {
  const warnings = [];
  const gs = { generateGUID: () => "0".repeat(32), getProperty: () => "acme", warn: (m) => warnings.push(m) };
  const out = vm.runInNewContext(script, { inputs, gs }, { timeout: 2000 });
  return { out: JSON.parse(JSON.stringify(out)), warnings };
}
function check(name, got, want) {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`${ok ? "ok   " : "FAIL "} ${name}${ok ? "" : `: got ${JSON.stringify(got)}`}`);
  if (!ok) fails++;
}
const prompt = (p) => run(REQUEST, { prompt: p }).out.body;
const flags = (script, body) => {
  const r = run(script, { response_body: body });
  return [r.out.security.flagged, r.out.safety.flagged, r.warnings.length];
};

check("request: plain text", prompt("hello").prompt, "hello");
check("request: every text field of an object", prompt({ prompt: "a", tool_output: "b" }).prompt, "a\nb");
check("request: nested tool results", prompt({ messages: [{ role: "user", content: [{ type: "tool_result", content: [{ type: "text", text: "deep" }] }] }] }).prompt, "deep");
check("request: a value with no text goes as JSON", prompt({ type: "x" }).prompt, '{"type":"x"}');
const long = prompt("S".repeat(9000) + "M".repeat(9000) + "E".repeat(9000));
check("request: long text is cut to the scan limit and marked", [long.prompt.length <= 16000, long.prompt[0], long.prompt.slice(-1), long.metadata.truncated, long.metadata.chars], [true, "S", "E", true, 27000]);

const closed = RESPONSE.replace("var FAIL_CLOSED = false;", "var FAIL_CLOSED = true;");
check("response: injection blocks as security", flags(RESPONSE, { action: "block", controls: ["llm_evasion"], blocked_by: ["llm_evasion"] }), [true, false, 0]);
check("response: harmful content blocks as safety", flags(RESPONSE, { action: "block", controls: ["general_misuse"], blocked_by: ["general_misuse"] }), [false, true, 0]);
check("response: a Detect-mode control is not flagged", flags(RESPONSE, { action: "detect", controls: ["llm_evasion"], blocked_by: [] }), [false, false, 0]);
check("response: a block with no control (kill switch) is flagged", flags(RESPONSE, { action: "block", controls: [], blocked_by: [] }), [true, false, 0]);
check("response: allow is not flagged", flags(RESPONSE, '{"action":"allow","controls":[],"blocked_by":[]}'), [false, false, 0]);
for (const [name, body] of [["an empty answer", ""], ["an error", { error: "unauthorized" }], ["no answer", null]]) {
  check(`response: ${name} is let through with a warning (fail open)`, flags(RESPONSE, body), [false, false, 1]);
  check(`response: ${name} is flagged (fail closed)`, flags(closed, body), [true, false, 1]);
}
process.exit(fails ? 1 : 0);
