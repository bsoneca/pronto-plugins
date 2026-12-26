package releasecron

// The scratch driver's public origin is a data URL. No case contacts a site or a board.
verificationCases: [string]: {
	initial: *"new" | "serving" | "verified"
	write:   *"record" | "fail" | "noop" | "race"
	probes:  *{home: {path: "ready", has: ["ready"]}} | {...}
	code:    0 | 1
	calls:   string
}
verificationCases: {
	"missing probes":          {probes: close({}), code: 1, calls: "release"}
	"bad answer":              {probes: {home: {path: "starting", has: ["ready"]}}, code: 1, calls: "release"}
	"write failed":            {write: "fail", code: 1, calls: "release mark"}
	"write did nothing":       {write: "noop", code: 1, calls: "release mark"}
	"deployment changed":      {write: "race", code: 1, calls: "release mark"}
	"verified after release":  {code: 0, calls: "release mark"}
	"retry without deploying": {initial: "serving", code: 0, calls: "mark"}
	"retry still fails":       {initial: "serving", write: "fail", code: 1, calls: "mark"}
	"already verified":        {initial: "verified", code: 0, calls: ""}
}
