package flagged

// What the app declares of itself; the fixture declares no sign-in provider (render.nu reads capabilities.auth).
// It declares upstream's feature flags (1.33 on), so compose's migrate service carries the dev deployment's PRONTO_DEPLOYMENT, which a release replaces (contract_test.nu).
code: capabilities: {}
code: flagDefinitions: flags: beta: {
	state: "ENABLED"
	variants: {on: true, off: false}
	defaultVariant: "off"
}
