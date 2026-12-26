// What an http step does with a redirect it was answered: its answer, or where it asks again and how.
// A write (anything but GET or HEAD) is asked again only after a 301, 302 or 303, and then as GET with no body, as a browser would; any other
// 3xx (307 and 308 above all, which would repeat it with its body) is the step's answer, decided before its Location is read, so a Location
// that is no address is the answer too. A read follows every 3xx with a Location; a 303 asks again as GET.
export type Follow = { answer: true } | { answer: false; next: URL; get: boolean };

export const follow = (status: number, method: string, location: string | undefined, at: URL): Follow => {
  if (location === undefined) return { answer: true };
  const write = method !== "GET" && method !== "HEAD";
  if (write && ![301, 302, 303].includes(status)) return { answer: true };
  return { answer: false, next: new URL(location, at), get: status === 303 || ((status === 301 || status === 302) && write) };
};
