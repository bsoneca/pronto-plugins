// linkedom compiles a selector again on every matches() and closest(). One draw asks thousands of
// both, and QuickJS spends most of the draw compiling, so each selector is compiled once here.
import { compile } from "npm:css-select@5.2.2";

const MOST = 4000;
const isTag = (node) => node.nodeType === 1;
const getChildren = (node) => node.childNodes;
const getText = (node) => Array.isArray(node) ? node.map(getText).join("") : isTag(node) ? getText(getChildren(node)) : node.nodeType === 3 ? node.data : "";
const existsOne = (test, nodes) => nodes.some((node) => isTag(node) && (test(node) || existsOne(test, getChildren(node))));
const adapter = {
  isTag,
  getChildren,
  getText,
  existsOne,
  getAttributeValue: (el, name) => el.getAttribute(name),
  hasAttrib: (el, name) => el.hasAttribute(name),
  getName: (el) => el.localName.toLowerCase(),
  getParent: (el) => el.parentNode,
  getSiblings: (el) => el.parentNode ? getChildren(el.parentNode) : [el],
};

/** Has linkedom's Element answer matches() and closest() from selectors compiled once. */
export function keepSelectors(Element) {
  const { matches, closest } = Element.prototype;
  const kept = new Map();
  // A test outlives changes to the page, so css-select must not remember what it answered (cacheResults).
  const testOf = (selector) => {
    let test = kept.get(selector);
    if (!test) {
      test = compile(selector, { adapter, cacheResults: false });
      if (kept.size >= MOST) kept.clear();
      kept.set(selector, test);
    }
    return test;
  };
  // :scope is the element asked, and an XML document's names keep their case: both stay linkedom's.
  const other = (el, selector) => typeof selector !== "string" || selector.includes(":scope") || el.tagName === el.localName;
  Element.prototype.matches = function (selector) {
    return other(this, selector) ? matches.call(this, selector) : testOf(selector)(this);
  };
  Element.prototype.closest = function (selector) {
    if (other(this, selector)) return closest.call(this, selector);
    const test = testOf(selector);
    let el = this;
    while (el && !test(el)) el = el.parentElement;
    return el;
  };
}
