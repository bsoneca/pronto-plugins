// What an app's own script does with a page: it waits for its pictures before it shows them.
export default function mount(screen) {
  const at = (id) => screen.querySelector(`#${id}`);
  const names = ["late", "lost"];
  for (const name of names) {
    const img = at(name);
    const heard = (e) => {
      img.setAttribute("data-shown", e.type);
      at("sizes").textContent = names.map((n) => `${n} ${at(n).getAttribute("data-shown")} ${at(n).complete} ${at(n).naturalWidth}x${at(n).naturalHeight}`).join(", ");
    };
    for (const type of ["load", "error"]) img.addEventListener(type, heard, { once: true });
    img.src = name === "late" ? "/shell/img/wide.png" : "/shell/img/none.png";
  }
  return () => {};
}
