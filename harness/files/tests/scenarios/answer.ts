// What an http step's `expect.jsonTypes` asks of the parsed JSON answer (undefined when the text is no JSON at all): each named field is a top-level field of the answer itself, there
// and of the given type, whatever its value. A field that is missing, null, of another type, or only nested or named in a message is a miss;
// `expect.json` (a subset of values) is not involved. Each miss says what was wanted and what came back.
export type JsonType = "string" | "number" | "boolean" | "object" | "array";

const a = (t: string) => `${/^[aeiou]/.test(t) ? "an" : "a"} ${t}`;
const typeOf = (v: unknown): string => (v === null ? "null" : Array.isArray(v) ? "array" : typeof v);

export function typeMisses(json: unknown, want: Record<string, JsonType>): string[] {
  const top = typeOf(json) === "object";
  return Object.entries(want).flatMap(([field, type]) => {
    if (json === undefined) return [`${field}: ${a(type)}, but the answer is not JSON`];
    if (!top) return [`${field}: ${a(type)}, but the answer is ${typeOf(json)}, not an object with fields`];
    if (!Object.hasOwn(json as object, field)) return [`${field}: ${a(type)}, but the answer has no top-level ${field}`];
    const got = (json as Record<string, unknown>)[field];
    return typeOf(got) === type ? [] : [`${field}: ${a(type)}, but it is ${typeOf(got)} ${typeof got === "number" ? String(got) : JSON.stringify(got)?.slice(0, 60)}`];
  });
}
