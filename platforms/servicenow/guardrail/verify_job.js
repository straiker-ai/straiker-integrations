// Straiker guardian verify: runs the STORED transformer scripts exactly as AI Guardian would,
// through the same Connection & Credential alias, with synthetic samples. No Now Assist prompt.
// Logs only status, flags, categories and the Straiker turn id. Never the key or the text.
function L(m) { gs.info(STRK_MARK + "|" + m); }
try {
	var TRANSFORMER = "__TRANSFORMER__";
	var SAMPLES = __SAMPLES__;
	var tr = new GlideRecord("sys_generative_ai_custom_guardian_transformer");
	if (!tr.get(TRANSFORMER)) throw "transformer not found";
	var evaluator = new GlideScopedEvaluator();
	var run = function(field, inputs) {
		evaluator.putVariable("inputs", inputs);
		return evaluator.evaluateScript(tr, field, null);
	};
	var info = new sn_cc.ConnectionInfoProvider().getConnectionInfo(tr.getValue("connection"));
	if (!info) throw "alias has no active connection";
	var url = info.getAttribute("connection_url");
	var header = info.getCredentialAttribute("header") || "Authorization";
	var key = info.getCredentialAttribute("api_key");
	if (!url || !key) throw "connection URL or credential missing";
	for (var name in SAMPLES) {
		var req = run("request_transformer", { prompt: SAMPLES[name], threshold_setting: {}, connection_attributes: {} });
		var rm = new sn_ws.RESTMessageV2();
		rm.setEndpoint(url);
		rm.setHttpMethod("post");
		rm.setHttpTimeout(25000);
		for (var h in (req.headers || {})) rm.setRequestHeader(h, req.headers[h]);
		rm.setRequestHeader(header, key);
		rm.setRequestBody(JSON.stringify(req.body));
		var resp = rm.execute();
		var status = resp.getStatusCode();
		var raw = resp.getBody();
		var parsed = null;
		try { parsed = JSON.parse(raw); } catch (e) { parsed = null; }
		var out = run("response_transformer", { response_body: parsed, threshold_setting: {} });
		L(JSON.stringify({
			sample: name,
			status: status,
			action: parsed && parsed.action,
			controls: parsed && parsed.controls,
			turn_id: parsed && parsed.turn_id,
			security: out && out.security,
			safety: out && out.safety,
			request_keys: Object.keys(req.body || {})
		}));
	}
} catch (e) {
	L("ERR " + e);
}
L("END");
