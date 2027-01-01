// What a field's `pattern` accepts, as a regular expression over its whole value, or null for one that cannot be read,
// which a browser ignores. A browser reads it with the v flag. QuickJS refuses with that flag some that a browser takes,
// as [^@ ], and the u flag reads those the same. The u flag also takes some that a browser refuses, as [(], so here such
// a pattern holds the field to it where a browser would ignore it.
export function patternOf(source) {
  for (const flag of ["v", "u"]) {
    try { return new RegExp(`^(?:${source})$`, flag); } catch { /* the next flag, or no pattern */ }
  }
  return null;
}
