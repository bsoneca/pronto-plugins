// The graph plugin's pure core (graph/graph.js) on a fixture of {path: text}: the cases name its
// files and read what it makes of them.
import { affected, closure, extract, extractLink, keyInputs, link, stripComments, unowned } from "../../graph/graph.js";
export { impact, compare } from "../../harness/files/tests/impact.js";
export { scenarioImpact } from "../../harness/files/tests/scenarios/impact.js";

// `links` are the paths of the fixture that are symlinks: their text is what they point at.
const graphOf = (files, apps, links = []) => {
  const set = new Set(links);
  return link(Object.keys(files), (p) => (set.has(p) ? extractLink(p, files[p]) : extract(p, files[p])), { apps, links: set });
};
export const edges = (files, apps, links) => graphOf(files, apps, links).edges;
export const nodes = (files, apps) => Object.keys(graphOf(files, apps).nodes);
export const closed = (files, apps, node) => closure(graphOf(files, apps), node);
export const reaches = (files, apps, changed, inert = [], links) => affected(graphOf(files, apps, links), changed, inert);
export const inputs = (files, apps, node, part, spec) => keyInputs(graphOf(files, apps), node, part, spec);
export const stripped = (path, text) => stripComments(path, text);
export const unownedOf = (files, apps, inert = []) => unowned(graphOf(files, apps), Object.keys(files), inert);
