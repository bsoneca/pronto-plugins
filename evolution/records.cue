package evolution

#ID:     string & =~"^[a-z][a-z0-9-]{0,63}$"
#Digest: string & =~"^[0-9a-f]{64}$"
#Limit:  int & >0 & <=9007199254740991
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
