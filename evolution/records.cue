package evolution

#ID:     string & =~"^[a-z][a-z0-9-]{0,63}$"
#Digest: string & =~"^[0-9a-f]{64}$"
#Limit:  int & >0 & <=9007199254740991
#Subscription: string & =~"^[a-z][a-z0-9-]{0,31}$" // devflow/usage.ts subscriptionName
#Case: {
	id!:           #ID
	app!:          #ID
	tree!:         #Digest
	request!:      string & !=""
	dependencies!: #Digest
	failure!:      #ID
	privateChecks!: [#ID, ...#ID]
}
#Experiment: {
	id!:        #ID
	caseId!:    #ID
	split!:     "development" | "audit"
	baseline!:  #Digest
	candidate!: #Digest
	model!:     #ID
	tools!:     #Digest
	isolation!: #Digest
	editable!: [string & =~"^[a-zA-Z0-9_-]+[.]js$", ...string & =~"^[a-zA-Z0-9_-]+[.]js$"]
	repetitions!: #Limit
	minimumMs!:   #Limit
	attempts!:    #Limit
	runtimeMs!:   #Limit
	freshnessMs!: #Limit
	reserve!:     number & >0 & <100
	// Each role's subscription, by the label of its usage reading (devflow/usage.ts), never the
	// account's name. Two roles may share one.
	subscriptions!: {engineer!: #Subscription, reviewer!: #Subscription, optimizer!: #Subscription}
	startsMs!:    #Limit
	expiresMs!:   #Limit & >startsMs
}
#Plan: {
	fixture!: #Case
	experiment!: #Experiment & {caseId: fixture.id}
}
#Result: {
	experiment!: #ID
	caseId!:     #ID
	arm!:        "baseline" | "candidate"
	repetition!: #Limit
	patch!:      #Digest
	gateExit!:   uint8
	tokens!:     uint
	elapsedMs!:  uint
	failure!:    "none" | "timeout" | "infrastructure" | "regression" | "invalid"
	verdict!:    "verified" | "failed" | "rejected" | "inconclusive"
	if verdict == "verified" {gateExit: 0, failure: "none"}
}

// The practices reviewer held still (reviewer.sh): each file that shapes its input by
// sha256, from one commit of the app repository and upstream's files. Its digest is a
// review's reviewer.
#ReviewerPin: {
	commit!: #Commit
	prompt!: #Digest
	schema!: #Digest
	builder!: {
		".github/codex-review/review.sh"!:   #Digest
		".github/codex-review/outbound.sh"!: #Digest
		[string]:                            #Digest
	}
	rules!: {"AGENTS.md"!: #Digest, [string]: #Digest}
	upstream!: {commit!: #Commit, files!: {[string]: #Digest}}
	model!:    string & =~"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"
	effort!:   "minimal" | "low" | "medium" | "high" | "xhigh"
	codex!:    #Version
	gitleaks!: #Version
	// As installed: `git --version` and `python3 --version`.
	git!:    string & =~"^git version "
	python!: string & =~"^Python "
}
#Commit:  string & =~"^[0-9a-f]{40}$"
#Version: string & =~"^[0-9]+[.][0-9]+[.][0-9]+$"

// Attempts, tokens and time recorded in the store, reserved before each attempt.
#Spent: {attempts!: uint, tokens!: uint, elapsedMs!: uint, unknown!: uint}

// One ranking, bound to its digest and to what it was judged against. Development and
// audit defects are disjoint.
#Freeze: {
	experiment!:  #ID
	ranking!:     #Digest
	// A skill trial fixes one lookup for both arms. Then ranking is the finalist
	// instruction and baseline the current one.
	lookup?:      #Digest
	baseline?:    #Digest
	pinned!:      #Digest
	development!: [#ID, ...#ID]
	audit!:       [#ID, ...#ID]
	repetitions!: #Limit & >=2
	minimumMs!:   #Limit
	charged!:     #Spent
}

// Ids, counts and arm order only. No patch, source or transcript fits here.
#Audit: {
	experiment!: #ID
	ranking!:    #Digest
	lookup?:     #Digest
	baseline?:   #Digest
	gained!:     [...#ID]
	lost!:       [...#ID]
	incomplete!: [...#ID]
	rejected!:   [...#ID]
	retained!:   [...#ID]
	unstable!:   [...#ID]
	verdict!:    "review" | "keep" | "inconclusive"
	savedMs?:    number
	noiseMs!:    uint
	order!:      [...{defect!: #ID, arm!: "baseline" | "candidate", repetition!: #Limit}]
	usage!:      #Spent
}

// What a recursion run needs before the editable improver starts. A maintainer
// writes the cap. The useful change names an audit report in the store by digest.
#Useful: {
	experiment!: #ID
	improver!:   "fixed"
	report!:     #Digest
	origin!:     "synthetic" | "live"
}
#Cap: {
	experiment!: #ID
	attempts!:   #Limit
	tokens!:     #Limit
	elapsedMs!:  #Limit
	approvedBy!: string & =~"\\S"
}

// text is the digest of the whole finding, which stays in the private store.
#Finding: {priority!: "P1" | "P2", text!: #Digest}
// reviewer is the digest of everything that shapes a review.
#Reading: {
	reviewer!: #Digest
	findings!: [...#Finding]
}
#Pair: [#Reading, #Reading]
#Revision: {
	// passed: kept its behavior, tests and rules. failed: did not, so nobody reviews it.
	// unavailable: a gate or a reviewer was missing.
	outcome!: "passed" | "failed" | "unavailable"
	if outcome == "passed" {reviews!: #Pair}
}
#Change: {
	id!:        #ID
	app!:       #ID
	family!:    #ID
	start!:     #Pair
	baseline!:  [#Revision, ...#Revision]
	candidate!: [#Revision, ...#Revision]
}
// null: the try could not run.
#Tries: [bool | null, bool | null, bool | null]
#Bug: {
	id!:        #ID
	baseline!:  #Tries
	candidate!: #Tries
	rerun?: {baseline!: #Tries, candidate!: #Tries}
}
// A maintainer names the defect behind each finding of a change that has a P1,
// without seeing its arm. null: the starting commit already had it, or it is no
// defect.
#Findings: {
	experiment!:   #ID
	reviewer!:     #Digest
	seed!:         #Digest
	runs!:         #Limit
	// How many cases were frozen before the audit opened.
	planned!: {changes!: #Limit, bugs!: #Limit}
	// Extra failed revisions the pilot showed between runs of one instruction.
	failureMargin!: uint
	changes!: [#Change, #Change, ...#Change]
	bugs!: [#Bug, #Bug, ...#Bug]
	rulings!: [#Digest]: #ID | null
}

// One case of the findings study. Changes share a family when one names the other
// or its issue, directly or through a chain of such links.
#Unit: {id!: #ID, app!: #ID, family!: #ID}

// What the maintainer fixes before the pilot. baseline is the digest of the current
// instruction. The controller draws the seed. It would show the arm behind a ruling, so
// the maintainer who rules never sees it.
#Study: {
	experiment!:  #ID
	reviewer!:    #Digest
	seed!:        #Digest
	baseline!:    #Digest
	runs!:        #Limit
	maxAttempts!: #Limit
	maxLength!:   #Limit
	expiresMs!:   #Limit
	development!: [#Unit, #Unit, ...#Unit]
}

// The baseline three times on every development case. rulings names the defect behind
// each finding of a change that has a P1, by the digest of its text.
#Pilot: {
	experiment!: #ID
	changes!: [...{id!: #ID, start!: #Pair, runs!: [#Revision, #Revision, #Revision]}]
	rulings!: [#Digest]: #ID | null
}

// How many changes, in how many families, the audit needs, from simulating the whole pass rule on the pilot.
// fixRates is an assumption: the pilot does not run the bugs.
#Size: {
	experiment!: #ID
	pilot!:      #Digest
	drop!:       number & >0 & <1
	power!:      number & >0 & <1
	trials!:     #Limit
	fixRates!: [number & >=0 & <=1, number & >=0 & <=1, ...number & >=0 & <=1]
	// The interval is too narrow for fewer than 8 families.
	#Families: #Limit & >=8
	tried!: [...{changes!: #Limit, families!: #Families, failureMargin!: uint, passed!: number & >=0 & <=1}]
	// null: no size tried was enough, so nothing freezes.
	chosen!: null | {changes!: #Limit, families!: #Families, failureMargin!: uint}
}

// One finalist, bound to what it will be judged against.
#Trial: {
	experiment!: #ID
	finalist!:   #Digest
	study!:      #Digest
	size!:       #Digest
	pinned!:     #Digest
	changes!: [#Unit, #Unit, ...#Unit]
	bugs!: [#Unit, #Unit, ...#Unit]
	charged!: #Spent
}

// Digests, counts and names only. No finding, patch or instruction fits here.
#Verdict: {
	experiment!: #ID
	finalist!:   #Digest
	baseline!:   #Digest
	reviewer!:   #Digest
	verdict!:    "review" | "keep"
	conditions!: {fewerFindings!: bool, noAddedP1!: bool, noExtraFailures!: bool, noLostBugs!: bool}
	// The required marks matter: a plain value here would fill in a missing condition.
	if verdict == "review" {
		conditions!: {fewerFindings!: true, noAddedP1!: true, noExtraFailures!: true, noLostBugs!: true}
		difference!: {high!: <0, ...}
		addedP1!: []
		lostBugs!: []
	}
	#Range: {low!: number, high!: number}
	#Arms: {baseline!: number, candidate!: number}
	apps!: [#ID]: {changes!: #Limit, #Arms}
	families!:      #Limit
	difference!:    #Range
	addedP1!: [...string]
	failed!:        #Arms
	lostBugs!: [...#ID]
	fixes!:         #Arms
	bugDifference!: #Range
	// How often these bugs have judged a finalist in this store, this one included.
	bugUses!: #Limit
	// Runs reserved during the audit and never recorded, such as a retried outage.
	unrecorded!: uint
	// Extra failed revisions this audit allowed.
	failureMargin!: uint
	// What the size was chosen for, so a weak audit shows.
	drop!:  number & >0 & <1
	power!: number & >0 & <1
	fixRates!: [...number & >=0 & <=1]
	usage!:   #Spent
}
