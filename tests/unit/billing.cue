// What the billing service logs of a failed answer (billing/service.ts brief): one line, the status
// beside at most 120 characters of the body, never a page a line at a time.
package unit

_page: "<html><head>\n<meta http-equiv=\"content-type\" content=\"text/html;charset=utf-8\">\n<title>500 Server Error</title>\n<style>body{margin:0}</style></head>\n<body><h1>Error</h1>\n<h2>The server encountered a temporary error.</h2></body></html>"

cases: {
	"an HTML error page is its title, on one line": {suite: "billing", steps: [
		{call: "billing.brief", args: [_page], expect: "500 Server Error"},
	]}
	"a body without a title has its tags stripped and its whitespace collapsed": {suite: "billing", steps: [
		{call: "billing.brief", args: ["<p>Bad\n\n  gateway</p>\n<br/>try again"], expect: "Bad gateway try again"},
		{call: "billing.brief", args: [""], expect: ""},
	]}
	"a long body is cut to 120 characters, marked": {suite: "billing", steps: [
		{call: "probe.repeat", args: ["ab ", 100]}, {keep: "long"},
		{call: "billing.brief", args: ["$long"]}, {keep: "cut"},
		{call: "probe.length", args: ["$cut"], expect: 120},
		{call: "probe.includes", args: ["$cut", "..."], expect: true},
	]}
	"a neighbour not up yet is waited for in the startup window, any other failure fails": {suite: "billing", steps: [
		{call: "billing.grantVerdict", args: [false, 2000, true], expect: "wait"},
		{call: "billing.grantVerdict", args: [false, 59999, true], expect: "wait"},
		{call: "billing.grantVerdict", args: [false, 60000, true], expect: "fail"},
		{call: "billing.grantVerdict", args: [false, 70000, true], expect: "fail"},
		{call: "billing.grantVerdict", args: [true, 2000, true], expect: "fail"},
		{call: "billing.grantVerdict", args: [false, 2000, false], expect: "fail"},
	]}
}

// PRONTO-2395: pgroll skips a migration it has applied, so the trial's migration is what production applied on
// 2026-11-07 (its sha-256 below) and stays so; what it got wrong, a consent overwritten by the next ask, is the
// ticket migration's: each ask its own row, and billing_trial_ask never writes billing.trial.
cases: "the trial's migration is production's as applied, and the ticket migration keeps a recorded consent": {suite: "billing", steps: [
	{call: "billingNames.trialMigrations"}, {keep: "m"},
	{get: "trialSha256", expect: "5bfb59507777baa039b760151fba33695868fb5dea77fcf900264ce51631307c", why: "an applied migration is never edited; this is the body production holds"},
	{use: "m"},
	{get: "trialCreatesTicket", expect: false, why: "billing.trial_ticket is the forward migration's"},
	{use: "m"},
	{get: "ticketCreates", expect: true},
	{use: "m"},
	{get: "askWritesTicket", expect: true, why: "an ask is its own ticket row, two tabs or a refresh never meet"},
	{use: "m"},
	{get: "askWritesTrial", expect: false, why: "the consent recorded in billing.trial is not written by an ask, by insert or by update"},
	{use: "m"},
	{get: "takeKeepsTicket", expect: true, why: "a taken ticket is marked, not deleted: it keeps its terms and its made_at"},
	{use: "m"},
	{get: "askSparesTaken", expect: true, why: "an ask's cleanup deletes only untaken stale tickets"},
]}
