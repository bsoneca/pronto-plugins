// A plan's name, judged by one rule (billing/rules.cue: nameMax code points, nameText): the CUE spec
// and the broker's parsePublished are tried on the same names, and any disagreement fails.
package unit

cases: {
	"a name of 80 supplementary characters is accepted, 81 refused, by CUE and the broker alike": {suite: "billing", steps: [
		{call: "probe.repeat", args: ["𝐀", 80]}, {keep: "ok"},
		{call: "billingNames.accepted", args: ["$ok"], expect: true},
		{call: "probe.repeat", args: ["𝐀", 81]}, {keep: "over"},
		{call: "billingNames.accepted", args: ["$over"], expect: false},
	]}
	"a name of blanks only is refused by CUE and the broker alike": {suite: "billing", steps: [
		{call: "billingNames.accepted", args: ["   "], expect: false},
		{call: "billingNames.accepted", args: [" \t\n\r\f "], expect: false},
		{call: "billingNames.accepted", args: [""], expect: false},
	]}
	"a no-break or other Unicode space is text, so a name of it is accepted by both": {suite: "billing", steps: [
		{call: "billingNames.accepted", args: [" "], expect: true},
		{call: "billingNames.accepted", args: ["　 "], expect: true},
	]}
	"the broker trims only the blank the rule names": {suite: "billing", steps: [
		{call: "billingNames.kept", args: ["  Plus \n"], expect: "Plus"},
		{call: "billingNames.kept", args: [" Plus "], expect: " Plus "},
	]}
	"a lone surrogate, however placed, is refused by CUE and the broker alike; a pair is a character": {suite: "billing", steps: [
		{call: "billingNames.acceptedUnits", args: [[0xD800]], expect: false},
		{call: "billingNames.acceptedUnits", args: [[0x50, 0xDC00, 0x6C]], expect: false},
		{call: "billingNames.acceptedUnits", args: [[0x50, 0xD83D]], expect: false},
		{call: "billingNames.acceptedUnits", args: [[0xD83D, 0xDE00]], expect: true},
	]}
	"a name holding NUL, ESC, DEL, a C1 control or a vertical tab is refused by CUE and the broker alike": {suite: "billing", steps: [
		{call: "billingNames.accepted", args: ["Pl\u0000us"], expect: false},
		{call: "billingNames.accepted", args: ["\u001bPlus"], expect: false},
		{call: "billingNames.accepted", args: ["Plus\u007f"], expect: false},
		{call: "billingNames.accepted", args: ["Pl\u0085us"], expect: false},
		{call: "billingNames.accepted", args: ["Pl\u000bus"], expect: false},
		// The blank the rule trims, inside a name, is still text.
		{call: "billingNames.accepted", args: ["Pl\tus"], expect: true},
	]}
	"accented names, emoji and a raw BOM or line separator are accepted by both": {suite: "billing", steps: [
		{call: "billingNames.accepted", args: ["Plano Básico Açaí"], expect: true},
		{call: "billingNames.accepted", args: ["Premium 🚀"], expect: true},
		{call: "billingNames.accepted", args: ["\ufeffPlus"], expect: true},
		{call: "billingNames.accepted", args: ["Pl\u2028us"], expect: true},
	]}
	"the broker trims control-free blank only": {suite: "billing", steps: [
		{call: "billingNames.kept", args: ["\tPlus\u001b"], expect: null},
	]}
}
