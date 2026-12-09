// The files every plugin that exports a value of the program writes into the app, from one source
// (exports.nu): pronto/exports.nu, which evaluates the program once for all their generate rules.
// And the files every plugin that reads where pronto wrote a file writes (layout.nu, layout.ts):
// pronto/layout.nu and pronto/layout.ts, which say where, on the layout of the pronto that wrote the app.
@extern(embed)
package common

exportsNu: _ @embed(file="exports.nu", type=text)
layoutNu:  _ @embed(file="layout.nu", type=text)
layoutTs:  _ @embed(file="layout.ts", type=text)
