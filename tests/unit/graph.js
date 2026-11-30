// The graph plugin's pure core (graph/graph.js) on a fixture of {path: text}: the cases name its
// files and read what it makes of them.
import { affected, closure, keyInputs, scan, stripComments } from "../../graph/graph.js";

const graphOf = (files, apps) => scan(files, { apps });
export const edges = (files, apps) => graphOf(files, apps).edges;
export const nodes = (files, apps) => Object.keys(graphOf(files, apps).nodes);
export const closed = (files, apps, node) => closure(graphOf(files, apps), node);
export const reaches = (files, apps, changed, inert = []) => affected(graphOf(files, apps), changed, inert);
export const inputs = (files, apps, node, part, spec) => keyInputs(graphOf(files, apps), node, part, spec);
export const stripped = (path, text) => stripComments(path, text);
