// Phase 2 egress CONNECT gateway pure logic (factory/sandbox/gateway/gateway.js).
package unit

cases: {
	"factory gateway: parseConnectLine accepts only valid CONNECT host:port HTTP/1.x lines": {suite: "factory", steps: [
		{call: "factorygw.parseConnectLine", args: ["CONNECT API.ANTHROPIC.COM:443 HTTP/1.1\r\nHost: api.anthropic.com:443"], expect: {ok: true, host: "api.anthropic.com", port: 443}},
		{call: "factorygw.parseConnectLine", args: ["GET https://api.anthropic.com/ HTTP/1.1"], holds: {ok: false, status: 405}},
		{call: "factorygw.parseConnectLine", args: ["CONNECT http://api.anthropic.com:443 HTTP/1.1"], holds: {ok: false, status: 400}},
		{call: "factorygw.parseConnectLine", args: ["CONNECT user@api.anthropic.com:443 HTTP/1.1"], holds: {ok: false, status: 400}},
		{call: "factorygw.parseConnectLine", args: ["CONNECT api.anthropic.com HTTP/1.1"], holds: {ok: false, status: 400}},
	]}
	"factory gateway: isAllowedTarget permits only allow-listed hosts on port 443 and blocks GitHub, IPs, metadata and non-443 ports": {suite: "factory", steps: [
		{call: "factorygw.isAllowedTarget", args: ["api.anthropic.com", 443], holds: {allowed: true, status: 200}},
		{call: "factorygw.isAllowedTarget", args: ["registry.npmjs.org", 443], holds: {allowed: true, status: 200}},
		{call: "factorygw.isAllowedTarget", args: ["api.anthropic.com", 80], holds: {allowed: false, status: 403}},
		{call: "factorygw.isAllowedTarget", args: ["github.com", 443], holds: {allowed: false, status: 403}},
		{call: "factorygw.isAllowedTarget", args: ["169.254.169.254", 443], holds: {allowed: false, status: 403}},
		{call: "factorygw.isAllowedTarget", args: ["192.168.5.2", 443], holds: {allowed: false, status: 403}},
		{call: "factorygw.isAllowedTarget", args: ["evil.example", 443], holds: {allowed: false, status: 403}},
	]}
	"factory gateway: formatAccessLog logs host, port, status and byte counts only": {suite: "factory", steps: [
		{call: "factorygw.formatAccessLog", args: [{ts: "2026-12-07T18:00:00Z", host: "api.anthropic.com", port: 443, allowed: true, status: 200, bytesIn: 512, bytesOut: 128}]},
		{expect: "{\"ts\":\"2026-12-07T18:00:00Z\",\"host\":\"api.anthropic.com\",\"port\":443,\"allowed\":true,\"status\":200,\"bytesIn\":512,\"bytesOut\":128}"},
	]}
}
