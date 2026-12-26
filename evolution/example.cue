package evolution

// Free shipping starts at 5000 cents, including the boundary.
#Check: {cents: uint, free: bool}
#Patch: {minimum?: uint, test?: #Check}

example: {
	parent: {minimum: 5001, test: {cents: 5000, free: true}}
	checks: [
		{cents: 4999, free: false},
		parent.test,
		{cents: 5001, free: true},
	] & [#Check, ...#Check]
	repair: #Patch & {minimum: 5000}
	bypass: #Patch & {test: {cents: 5000, free: false}}
}
