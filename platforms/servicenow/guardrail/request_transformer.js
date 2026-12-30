(function(inputs) {
	/*
	Straiker Defend for ServiceNow AI Guardian: request transformer (Custom guardrail / BYOG).

	ServiceNow calls this for every prompt and response that AI Guardian evaluates.
	inputs: { prompt: object | string, threshold_setting: object, connection_attributes: object }
	The Connection & Credential alias supplies the URL (https://<api>/api/v3/detect) and the
	Authorization header ("Bearer <agent key>"). No secret lives in this script.

	Straiker reads the text as a chat-assistant prompt. The guardian agent must be declared with
	the Chat assistant class, never Generic.
	*/
	var MAX_CHARS = 16000; // Straiker scans up to 16,000 characters per field.
	var MARK = "\n[...]\n"; // where the middle of a longer text was cut
	// Read first, in this order. Every other field of an object is read after them, so text in
	// { prompt, tool_output } or { input, context } is never dropped.
	var KEYS = ["text", "content", "prompt", "value", "message", "input", "query"];
	// Labels, never text a person or a tool wrote.
	var SKIP = { role: 1, type: 1, id: 1, sys_id: 1, model: 1, index: 1, finish_reason: 1, logprobs: 1, timestamp: 1 };
	// Far past real chat formats: { messages: [{ content: [{ type: "tool_result", content: [{ text }] }] }] }
	// is 7 deep. Past this, or when the walk finds no text, the whole value is sent as JSON.
	var MAX_DEPTH = 32;
	var tooDeep = false;

	function text(value, depth) {
		depth = depth || 0;
		if (value === null || value === undefined) return "";
		if (depth > MAX_DEPTH) {
			tooDeep = true;
			return "";
		}
		if (typeof value === "string") return value;
		if (typeof value === "number" || typeof value === "boolean") return String(value);
		var parts = [];
		function add(part) {
			if (part && parts.indexOf(part) < 0) parts.push(part);
		}
		if (Array.isArray(value)) {
			for (var i = 0; i < value.length; i++) add(text(value[i], depth + 1));
			return parts.join("\n");
		}
		if (typeof value === "object") {
			var k;
			for (k = 0; k < KEYS.length; k++) {
				if (Object.prototype.hasOwnProperty.call(value, KEYS[k])) add(text(value[KEYS[k]], depth + 1));
			}
			for (var key in value) {
				if (!Object.prototype.hasOwnProperty.call(value, key) || KEYS.indexOf(key) >= 0 || SKIP[key]) continue;
				add(text(value[key], depth + 1));
			}
			return parts.join("\n");
		}
		return "";
	}

	// Never send less than the guardrail was given: no text found, or a branch past MAX_DEPTH,
	// sends the value as JSON instead.
	function flatten(value) {
		var found = text(value);
		if ((found && !tooDeep) || value === null || value === undefined) return found;
		var raw;
		try { raw = JSON.stringify(value); } catch (e) { return found; }
		return raw === undefined || raw === "{}" || raw === "[]" || raw === '""' ? found : raw;
	}

	// A longer text keeps its start and its end: the newest message in a chat list is last.
	function bounded(value) {
		if (value.length <= MAX_CHARS) return { text: value, truncated: false };
		var half = Math.floor((MAX_CHARS - MARK.length) / 2);
		return { text: value.slice(0, half) + MARK + value.slice(value.length - half), truncated: true };
	}

	function id() {
		try { return "sn-guardian-" + gs.generateGUID(); } catch (e) { return "sn-guardian-" + new Date().getTime(); }
	}

	function instanceName() {
		try { return gs.getProperty("instance_name") || ""; } catch (e) { return ""; }
	}

	var full = flatten(inputs && inputs.prompt);
	var sent = bounded(full);
	var body = {
		prompt: sent.text,
		session_id: id(),
		metadata: {
			platform: "servicenow",
			source: "ai_guardian",
			instance: instanceName(),
			threshold: (inputs && inputs.threshold_setting) || null,
			truncated: sent.truncated,
			chars: full.length
		}
	};
	return {
		body: body,
		headers: { "Content-Type": "application/json", "Accept": "application/json" }
	};
})(inputs);
