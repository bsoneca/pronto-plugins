# The psql and pg_dump calls the fake kubectl saw, in order.
def db-calls [w: record]: nothing -> list<record> {
	let f = ($w.state | path join db.log)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json }
}
