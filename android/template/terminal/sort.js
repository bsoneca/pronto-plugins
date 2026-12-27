// QuickJS sorts a list already in order at the full price, where a browser's engine passes over it once.
// Omnishell sorts every row of a handler's tables before each run, so that pass is made here first.
const { sort } = Array.prototype;

/** Array.prototype.sort, which leaves a list alone when the comparator finds it in order. */
export function sortOnce(compare) {
  // A frozen list is refused even when in order, as in a browser.
  if (typeof compare !== "function" || Object.isFrozen(this)) return sort.call(this, compare);
  // A hole or an undefined goes last without being compared: the engine's own sort knows how.
  let i = 0;
  while (i < this.length && this[i] !== undefined && (i === 0 || !(compare(this[i - 1], this[i]) > 0))) i++;
  return i >= this.length ? this : sort.call(this, compare);
}
