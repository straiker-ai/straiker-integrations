(function(inputs) {
	/*
	Straiker Defend for ServiceNow AI Guardian: response transformer (Custom guardrail / BYOG).

	inputs: { response_body: object, threshold_setting: object }
	response_body is the /api/v3/detect verdict:
	  { action: "allow"|"detect"|"block", controls: [...fired, any mode], blocked_by: [...], turn_id, block_message }
	Returns the AI Guardian format for the "All" setting:
	  { security: { flagged, categories }, safety: { flagged, categories } }
	Straiker's policy is the only switch: only a control in Block mode flags, so the Straiker
	Console records "block" for exactly what AI Guardian blocked. A Detect-mode control is
	recorded and never flags. AI Guardian's own action (Log, or Block and log) is applied to a
	flagged prompt or response.
	*/
	var FLAG_WHEN = "blocked"; // "blocked": only Straiker Block-mode controls. "fired": any control that fires.
	var FAIL_CLOSED = false; // true: flag when Straiker's verdict is missing or unreadable.

	var SAFETY = { general_misuse: 1, racism: 1, sexism: 1 };

	function parse(value) {
		if (typeof value === "string") {
			try { return JSON.parse(value); } catch (e) { return null; }
		}
		return value && typeof value === "object" ? value : null;
	}

	function list(value) {
		var out = [];
		if (!Array.isArray(value)) return out;
		for (var i = 0; i < value.length; i++) {
			if (typeof value[i] === "string" && value[i]) out.push(value[i]);
		}
		return out;
	}

	function warn(verdict, raw) {
		// A revoked key (401) or an outage returns no verdict. Never silent, never the text itself.
		var detail = "";
		if (verdict) {
			var keys = ["error", "detail", "message", "status"];
			for (var k = 0; k < keys.length && !detail; k++) {
				if (typeof verdict[keys[k]] === "string" || typeof verdict[keys[k]] === "number") detail = String(verdict[keys[k]]).slice(0, 120);
			}
		}
		var size = typeof raw === "string" ? raw.length : raw ? -1 : 0;
		try {
			gs.warn("Straiker AI Guardian: no verdict from Straiker (" + (detail || (size === 0 ? "empty response, check the key" : "unreadable response")) +
				"). " + (FAIL_CLOSED ? "Flagged (fail closed)." : "Allowed (fail open)."));
		} catch (e) {}
	}

	var raw = inputs && inputs.response_body;
	var verdict = parse(raw);
	var known = verdict && typeof verdict.action === "string";
	if (!known) {
		warn(verdict, raw);
		var reason = ["straiker_unavailable"];
		return {
			security: { flagged: FAIL_CLOSED, categories: FAIL_CLOSED ? reason : [] },
			safety: { flagged: false, categories: [] }
		};
	}
	var action = verdict.action.toLowerCase();
	var blocked = action === "block" || action === "deny";
	var hits = FLAG_WHEN === "blocked" ? list(verdict.blocked_by) : list(verdict.controls);
	if (FLAG_WHEN === "blocked" && !blocked) hits = [];
	var security = [], safety = [];
	for (var i = 0; i < hits.length; i++) {
		if (SAFETY[hits[i]]) safety.push(hits[i]); else security.push(hits[i]);
	}
	// A block with no named control (kill switch, blocked user or session) is a security block.
	if (blocked && !security.length && !safety.length) {
		security.push("straiker_block");
	}
	return {
		security: { flagged: security.length > 0, categories: security },
		safety: { flagged: safety.length > 0, categories: safety }
	};
})(inputs);
