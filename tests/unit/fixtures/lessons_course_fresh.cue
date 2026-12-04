// The second course the lessons database cases run on (tests/unit/lessons_db.js, loaded beside lessons_course.cue): what the toy
// course lacks. `guests` (a guest plays, the app's price hook decides), a `setup` the page hands the adapter, and `also` tokens
// at two plies. Its price is half the plan's (the fixture's hook), so a case sees that the hook is asked for the course.
package lessons

lessons: courses: fresh: {
	flag:   "toy"
	guests: true
	locales: ["en", "pt-BR", "es"]
	hint: price: 10
	parts: [{
		id:      "only"
		teacher: "imp"
		army:    "bats"
		side:    "a"
		player:  0
		reward:  5
		bonus:   5
		complaints: [for n in [1, 2, 3, 4, 5, 6, 7, 8] {
			en:      "Hm, no (\(n))."
			"pt-BR": "Hm, nao (\(n))."
			es:      "Hm, no (\(n))."
		}]
		chapters: [{
			id: "f1"
			moves: ["a1", "b1", "a2"]
			shown: 0
			setup: "pos one"
			claim: "a2 ends it"
			intro: {en: "Start.", "pt-BR": "Comece.", es: "Empieza."}
			outro: {en: "Done.", "pt-BR": "Pronto.", es: "Hecho."}
			steps: {
				"0": also: ["a1x", "a1y"]
				"2": also: ["a2x"]
			}
		}]
	}]
}
